#import "AppDelegate.h"
#import "UnwiredLanguagePreferences.h"
#import <React/RCTBundleURLProvider.h>
#import <React/RCTDevMenu.h>
#import <ReactAppDependencyProvider/RCTAppDependencyProvider.h>
#import <os/log.h>
#if UNWIRED_NATIVE_TESTING
#import <QuartzCore/QuartzCore.h>
#import <React/RCTSurfacePresenter.h>
#import <ReactCommon/RCTHost.h>
#import <objc/runtime.h>
#endif
#import <GoogleSignIn/GoogleSignIn.h>

// UnwiredCommands.m: a window whose composer holds unsaved edits asks it before closing.
extern "C" BOOL UnwiredCloseGuarded(NSString *identifier);
extern "C" NSString *UnwiredGuardedWindow(void);
// UnwiredCommands.m: the Mail Profile each Inbox window's JavaScript last reported.
extern "C" NSString *UnwiredWindowProfile(NSString *identifier);
extern "C" void UnwiredRecordWindowProfile(NSString *identifier, NSString *profile);
// UnwiredCommands.m: whether an Inbox window's reader shows formatted mail, which zooms.
extern "C" BOOL UnwiredMessageZoomable(NSString *identifier);
// UnwiredCommands.m: whether an Inbox window's reader can print its open message.
extern "C" BOOL UnwiredMessagePrintable(NSString *identifier);
// UnwiredCommands.m: whether an Inbox window's list is selecting messages.
extern "C" BOOL UnwiredInboxSelecting(NSString *identifier);
// UnwiredCommands.m: whether a composer body's selected list items allow Increase or Decrease Indent.
extern "C" BOOL UnwiredComposerIndents(NSString *body, BOOL indent);
// ComposerFormatting.m: the key window's focused composer body.
extern "C" NSString *UnwiredFocusedComposerBody(void);
// ComposerFormatting.m: the composer body shows formatting shortcuts before JavaScript renders them.
extern "C" void UnwiredInstallComposerFormatting(void);

// Shared Swift in native/private-inbox receives APNs registration and Gmail wake hints.
@protocol UnwiredPushWakes
+ (void)registerDeviceToken:(NSData *)token;
+ (void)receiveRemoteNotification:(NSDictionary *)payload complete:(void (^)(NSString *))complete;
@end

@protocol UnwiredErrorReporting
+ (void)start;
@end

// Shared Swift in native/private-inbox posts New Mail Notifications and keeps the ones opened.
@protocol UnwiredNotifications
+ (void)start;
@end

@interface AppDelegate () <NSWindowRestoration>
@property(nonatomic, strong) RCTReactNativeFactory *reactFactory;
@property(nonatomic, strong) NSMutableArray<NSWindowController *> *inboxWindows;
@property(nonatomic, strong) NSMutableArray<NSWindowController *> *composerWindows;
@property(nonatomic, strong) NSWindowController *settingsWindow;
// Each Inbox window's sheet, by its identifier, from opening until it ends.
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSWindow *> *sheets;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSWindow *> *sheetParents;
// Each Inbox window's place token, by its identifier: AppKit saves it with the window, and the
// window's JavaScript keeps its chosen view and message under it in encrypted storage.
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *windowPlaces;
// The `mailto:` link each Inbox window was opened for, until its JavaScript takes it.
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *mailLinks;
@property(nonatomic, strong) NSNumber *settingsRequestSerial;
@property(nonatomic) NSUInteger nextWindowNumber;
@property(nonatomic) NSUInteger nextComposerNumber;
@property(nonatomic, copy) NSString *quittingWindow;
#if UNWIRED_NATIVE_TESTING
@property(nonatomic, strong) NSTimer *workTimer;
@property(nonatomic) NSUInteger workTicks;
@property(nonatomic, copy) NSString *sessionID;
@property(nonatomic, strong) dispatch_source_t stallProbe;
@property(nonatomic, strong) CADisplayLink *frameLink;
@property(nonatomic) double frameStart;
@property(nonatomic) double frameInterval;
@property(nonatomic, weak) NSTextView *editedText;
#endif
- (NSWindow *)openWindowWithProfile:(NSString *)profile;
- (NSWindow *)openWindowWithProfile:(NSString *)profile newMessage:(BOOL)newMessage draft:(NSString *)draft;
- (NSWindow *)openWindowWithProfile:(NSString *)profile newMessage:(BOOL)newMessage draft:(NSString *)draft
    place:(NSString *)place link:(NSString *)link;
@end

@implementation AppDelegate

// Before launch finishes, so a notification that launches the application is kept. AppKit restores
// windows next, so React Native is ready for them.
- (void)applicationWillFinishLaunching:(NSNotification *)notification
{
  // Mail has no tabs: without this AppKit adds its tab commands and merges windows into tabs.
  NSWindow.allowsAutomaticWindowTabbing = NO;
  // Settings › Appearance (appearance-settings.tsx) stores Light or Dark; System leaves AppKit's.
  NSString *appearance = [NSUserDefaults.standardUserDefaults stringForKey:@"UnwiredAppearance"];
  if ([appearance isEqualToString:@"light"]) {
    NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
  } else if ([appearance isEqualToString:@"dark"]) {
    NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  }
  [(Class<UnwiredNotifications>)NSClassFromString(@"UnwiredNotifications") start];
  self.dependencyProvider = [RCTAppDependencyProvider new];
  self.reactFactory = [[RCTReactNativeFactory alloc] initWithDelegate:self];
  self.inboxWindows = [NSMutableArray new];
  self.windowPlaces = [NSMutableDictionary new];
  self.mailLinks = [NSMutableDictionary new];
  self.composerWindows = [NSMutableArray new];
  self.sheets = [NSMutableDictionary new];
  self.sheetParents = [NSMutableDictionary new];
  // Here, so a link that launches the application arrives too.
  [[NSAppleEventManager sharedAppleEventManager] setEventHandler:self
      andSelector:@selector(handleURL:reply:) forEventClass:kInternetEventClass andEventID:kAEGetURL];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification
{
  [(Class<UnwiredErrorReporting>)NSClassFromString(@"UnwiredErrorReporting") start];
  [self installMenus];
  // Escape ends the key Inbox window's selecting, as its Done does, and is taken only then: with no
  // open sheet and outside typing, so sheets, popovers and text fields otherwise keep it. AppKit
  // sends no menu item Escape as a key equivalent, so it is taken here; JavaScript listens for the
  // window.
  [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
    NSWindow *window = NSApp.keyWindow;
    NSEventModifierFlags modifiers = NSEventModifierFlagShift | NSEventModifierFlagControl |
        NSEventModifierFlagOption | NSEventModifierFlagCommand;
    if (![event.charactersIgnoringModifiers isEqualToString:@"\033"] || (event.modifierFlags & modifiers) != 0 ||
        !UnwiredInboxSelecting(window.identifier) || window.sheetParent != nil ||
        window.attachedSheet != nil || UnwiredTypingFocus(window)) {
      return event;
    }
    [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredClearSelection" object:window.identifier];
    return nil;
  }];
  UnwiredInstallComposerFormatting();
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateLanguage:)
      name:UnwiredLanguageDidChange object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateLanguage:)
      name:NSCurrentLocaleDidChangeNotification object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(cancelWindowClose:)
      name:@"UnwiredWindowCloseCancelled" object:nil];
#if UNWIRED_NATIVE_TESTING
  self.sessionID = NSUUID.UUID.UUIDString;
  __weak AppDelegate *weakSelf = self;
  self.workTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) {
    AppDelegate *owner = weakSelf;
    owner.workTicks += 1;
    [owner recordLifecycle:@"work"];
  }];
  [self watchMainThread];
#endif
  [self recordLifecycle:@"launch"];
  // Ad-hoc builds lack the APNs entitlement; registration fails there and the interval poll remains.
  [NSApp registerForRemoteNotifications];
  // Every launch shows an Inbox window, the ones AppKit restored or a new one, except one from a
  // notification, which starts JavaScript without a window: Archive and Mark as Read act headless,
  // and a tap or Reply opens one. The default-launch key would also leave a relaunch that restores
  // saved state without a window.
  if (notification.userInfo[NSApplicationLaunchUserNotificationKey] == nil) {
    if (self.inboxWindows.count == 0) [self newWindow:nil];
    [NSApp activateIgnoringOtherApps:YES];
  } else if (self.inboxWindows.count == 0) {
    [self.reactFactory.rootViewFactory initializeReactHostWithLaunchOptions:nil
                                                       devMenuConfiguration:[RCTDevMenuConfiguration defaultConfiguration]];
  }
}

- (void)application:(NSApplication *)application didRegisterForRemoteNotificationsWithDeviceToken:(NSData *)deviceToken
{
  [(Class<UnwiredPushWakes>)NSClassFromString(@"UnwiredPushWakes") registerDeviceToken:deviceToken];
}

- (void)application:(NSApplication *)application didReceiveRemoteNotification:(NSDictionary<NSString *, id> *)userInfo
{
  [(Class<UnwiredPushWakes>)NSClassFromString(@"UnwiredPushWakes") receiveRemoteNotification:userInfo
      complete:^(NSString *result) {}];
}

// A `mailto:` link opens a new Inbox window of the Startup Profile, as File › New Message does with
// no Inbox window open, and its New Message holds the link's fields; any other URL is a Google
// sign-in callback.
- (void)handleURL:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply
{
  NSString *value = [[event paramDescriptorForKeyword:keyDirectObject] stringValue];
  if ([value.lowercaseString hasPrefix:@"mailto:"]) {
    [self openWindowWithProfile:nil newMessage:NO draft:nil place:nil link:value];
    [NSApp activateIgnoringOtherApps:YES];
    return;
  }
  NSURL *url = value ? [NSURL URLWithString:value] : nil;
  if (url) [[GIDSignIn sharedInstance] handleURL:url];
}

- (NSURL *)sourceURLForBridge:(RCTBridge *)bridge
{
  return [self bundleURL];
}

- (NSURL *)bundleURL
{
#if DEBUG
  return [[RCTBundleURLProvider sharedSettings] jsBundleURLForBundleRoot:@"index"];
#else
  NSURL *url = [NSBundle.mainBundle URLForResource:@"main" withExtension:@"jsbundle"];
  NSAssert(url != nil, @"Packaged JavaScript is required.");
  return url;
#endif
}

// AppKit reopens each Inbox window it saved with the Mail Profile it showed and its place token,
// following the system's setting for keeping windows when quitting.
+ (void)restoreWindowWithIdentifier:(NSUserInterfaceItemIdentifier)identifier state:(NSCoder *)state
    completionHandler:(void (^)(NSWindow *, NSError *))completionHandler
{
  if (![identifier hasPrefix:@"inbox-window-"]) {
    completionHandler(nil, nil);
    return;
  }
  NSString *profile = [state decodeObjectOfClass:NSString.class forKey:@"profile"];
  NSString *place = [state decodeObjectOfClass:NSString.class forKey:@"place"];
  completionHandler(
      [(AppDelegate *)NSApp.delegate openWindowWithProfile:profile newMessage:NO draft:nil place:place link:nil], nil);
}

- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app
{
  return YES;
}

- (void)window:(NSWindow *)window willEncodeRestorableState:(NSCoder *)state
{
  NSString *profile = UnwiredWindowProfile(window.identifier);
  if (profile != nil) [state encodeObject:profile forKey:@"profile"];
  NSString *place = self.windowPlaces[window.identifier];
  if (place != nil) [state encodeObject:place forKey:@"place"];
}

- (void)newWindow:(id)sender
{
  [self openWindowWithProfile:nil];
}

- (NSWindow *)openWindowWithProfile:(NSString *)profile
{
  return [self openWindowWithProfile:profile newMessage:NO draft:nil];
}

// A Draft closed in a New Message window whose Mail Profile no Inbox window shows returns in a
// new Inbox window's composer.
- (void)openWindowWithProfile:(NSString *)profile draft:(NSString *)draft
{
  [self openWindowWithProfile:profile newMessage:NO draft:draft];
}

// A new window names no Mail Profile, so it opens the Startup Profile. With `newMessage`, its
// JavaScript starts a Draft once its New Message is first available; with `draft`, its composer
// opens that Draft.
- (NSWindow *)openWindowWithProfile:(NSString *)profile newMessage:(BOOL)newMessage draft:(NSString *)draft
{
  return [self openWindowWithProfile:profile newMessage:newMessage draft:draft place:nil link:nil];
}

// A restored window keeps the place token AppKit saved; any other gets a new one. With `link`, a
// `mailto:` link, its JavaScript takes the link through UnwiredCommands, never as an initial
// property, which Debug builds log, and starts a Draft holding the link's fields.
- (NSWindow *)openWindowWithProfile:(NSString *)profile newMessage:(BOOL)newMessage draft:(NSString *)draft
    place:(NSString *)place link:(NSString *)link
{
  self.nextWindowNumber += 1;
  NSString *windowID = [NSString stringWithFormat:@"%lu", (unsigned long)self.nextWindowNumber];
  NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1040, 720)
      styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
      backing:NSBackingStoreBuffered defer:NO];
  window.title = [UnwiredNativeText(@"windowTitle") stringByReplacingOccurrencesOfString:@"{{number}}" withString:windowID];
  // The sidebar and panes run beneath the window controls; the reader's toolbar row shares their
  // row, which the empty unified toolbar gives its height. The title stays for the Window menu.
  window.titleVisibility = NSWindowTitleHidden;
  window.titlebarAppearsTransparent = YES;
  window.toolbar = [[NSToolbar alloc] initWithIdentifier:@"inbox-toolbar"];
  window.toolbarStyle = NSWindowToolbarStyleUnified;
  window.identifier = [@"inbox-window-" stringByAppendingString:windowID];
  window.accessibilityIdentifier = window.identifier;
  window.minSize = NSMakeSize(760, 480);
  window.releasedWhenClosed = NO;
  window.delegate = self;
  window.autorecalculatesKeyViewLoop = YES;
  window.restorationClass = AppDelegate.class;
  UnwiredRecordWindowProfile(window.identifier, profile);
  self.windowPlaces[window.identifier] = place.length > 0 ? place : NSUUID.UUID.UUIDString;
  NSMutableDictionary *properties =
      [@{@"windowId": windowID, @"place": self.windowPlaces[window.identifier]} mutableCopy];
  if (profile != nil) properties[@"profile"] = profile;
  if (newMessage) properties[@"newMessage"] = @YES;
  if (draft != nil) properties[@"draft"] = draft;
  if (link != nil) {
    self.mailLinks[window.identifier] = link;
    properties[@"mailLink"] = @YES;
  }
  NSView *rootView = [self.reactFactory.rootViewFactory viewWithModuleName:@"UnwiredMail"
      initialProperties:properties];
  NSViewController *content = [NSViewController new];
  content.view = rootView;
  // The Inbox fills a split view, beside the Mailboxes sidebar that UnwiredSidebar adds to it.
  NSSplitViewController *split = [NSSplitViewController new];
  split.view.frame = window.contentView.bounds;
  [split addSplitViewItem:[NSSplitViewItem splitViewItemWithViewController:content]];
  window.contentViewController = split;
  NSWindowController *controller = [[NSWindowController alloc] initWithWindow:window];
  [self.inboxWindows addObject:controller];
  [window center];
  [window setFrameTopLeftPoint:NSMakePoint(window.frame.origin.x + 24 * (self.inboxWindows.count - 1),
      NSMaxY(window.frame) - 24 * (self.inboxWindows.count - 1))];
  [controller showWindow:self];
  [window makeKeyAndOrderFront:self];
  [NSApp addWindowsItem:window title:window.title filename:NO];
  [self recordLifecycle:@"window-open"];
  return window;
}

// Expand in an Inbox window's composer moves its Draft into a New Message window of its own, which
// AppKit does not restore; closing it asks the composer, whose Save Draft returns the Draft to the
// `origin` Inbox window.
- (void)openComposerForDraft:(NSString *)draft profile:(NSString *)profile origin:(NSString *)origin
{
  self.nextComposerNumber += 1;
  NSString *windowID = [NSString stringWithFormat:@"%lu", (unsigned long)self.nextComposerNumber];
  NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 760, 640)
      styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
      backing:NSBackingStoreBuffered defer:NO];
  window.title = UnwiredNativeText(@"newMessageTitle");
  // The composer draws the window's toolbar row, with its title, beside the window controls; the
  // empty unified toolbar gives the title bar that row's height.
  window.titleVisibility = NSWindowTitleHidden;
  window.titlebarAppearsTransparent = YES;
  window.toolbar = [[NSToolbar alloc] initWithIdentifier:@"composer-toolbar"];
  window.toolbarStyle = NSWindowToolbarStyleUnified;
  window.identifier = [@"composer-window-" stringByAppendingString:windowID];
  window.restorable = NO;
  window.accessibilityIdentifier = window.identifier;
  // As short as the in-window composer's 420pt minimum, and wide enough that the toolbar row keeps
  // its Command input, From and Send.
  window.minSize = NSMakeSize(640, 420);
  window.releasedWhenClosed = NO;
  window.delegate = self;
  window.autorecalculatesKeyViewLoop = YES;
  NSView *rootView = [self.reactFactory.rootViewFactory viewWithModuleName:@"UnwiredComposer"
      initialProperties:origin == nil ? @{@"windowId": windowID, @"draft": draft, @"profile": profile}
          : @{@"windowId": windowID, @"draft": draft, @"profile": profile, @"origin": origin}];
  rootView.frame = window.contentView.bounds;
  NSViewController *content = [NSViewController new];
  content.view = rootView;
  window.contentViewController = content;
  NSWindowController *controller = [[NSWindowController alloc] initWithWindow:window];
  [self.composerWindows addObject:controller];
  [window center];
  [controller showWindow:self];
  [window makeKeyAndOrderFront:self];
  [NSApp addWindowsItem:window title:window.title filename:NO];
}

// Choose Folders… in an Inbox window's notice, or in Settings › Email Accounts, opens an IMAP
// connection's Spam and Trash choice as a sheet on that window.
- (void)openFolderChoiceInWindow:(NSString *)identifier connection:(NSString *)connection profile:(NSString *)profile
{
  [self openSheetInWindow:identifier name:@"folder-choice" width:480 module:@"UnwiredFolderChoice"
      properties:@{@"connection": connection, @"profile": profile}];
}

// Block Domain… in a reader's sender menu opens the domain's block sheet on that Inbox window.
- (void)openBlockDomainInWindow:(NSString *)identifier sender:(NSDictionary *)sender
{
  [self openSheetInWindow:identifier name:@"block-domain" width:400 module:@"UnwiredBlockDomain"
      properties:@{@"sender": sender}];
}

// Opens `module` as a sheet on the window, in a React root of its own whose `window` property names
// the sheet. It shows once `fitSheet` gives it a height. React Native macOS 0.83.0's Modal is
// iOS-only; remove these sheet methods when React Native macOS presents a Modal as a sheet.
- (void)openSheetInWindow:(NSString *)identifier name:(NSString *)name width:(CGFloat)width module:(NSString *)module
    properties:(NSDictionary *)properties
{
  NSWindow *window = [self.settingsWindow.window.identifier isEqualToString:identifier] ? self.settingsWindow.window : nil;
  for (NSWindowController *controller in self.inboxWindows) {
    if ([controller.window.identifier isEqualToString:identifier]) window = controller.window;
  }
  NSString *sheetID = [NSString stringWithFormat:@"%@-%@", identifier, name];
  if (window == nil || window.attachedSheet != nil || self.sheets[sheetID] != nil) return;
  NSWindow *sheet = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, width, 240)
      styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView
      backing:NSBackingStoreBuffered defer:NO];
  sheet.identifier = sheetID;
  sheet.accessibilityIdentifier = sheetID;
  sheet.restorable = NO;
  sheet.releasedWhenClosed = NO;
  sheet.autorecalculatesKeyViewLoop = YES;
  NSMutableDictionary *initial = [properties mutableCopy];
  initial[@"window"] = sheetID;
  NSView *rootView = [self.reactFactory.rootViewFactory viewWithModuleName:module initialProperties:initial];
  rootView.frame = sheet.contentView.bounds;
  NSViewController *content = [NSViewController new];
  content.view = rootView;
  sheet.contentViewController = content;
  self.sheets[sheetID] = sheet;
  self.sheetParents[sheetID] = window;
}

// The sheet takes its content's height, and shows once it first has one.
- (void)fitSheet:(NSString *)identifier height:(double)height
{
  NSWindow *sheet = self.sheets[identifier];
  if (sheet == nil || height <= 0) return;
  [sheet setContentSize:NSMakeSize(NSWidth(sheet.contentView.frame), ceil(height))];
  if (sheet.sheetParent != nil) return;
  [self.sheetParents[identifier] beginSheet:sheet completionHandler:^(NSModalResponse response) {
    // The parent can close and reopen its sheet before this completion arrives.
    if (self.sheets[identifier] == sheet) [self forgetSheet:identifier];
  }];
}

- (void)closeSheet:(NSString *)identifier
{
  NSWindow *sheet = self.sheets[identifier];
  if (sheet.sheetParent != nil) {
    [sheet.sheetParent endSheet:sheet];
  } else {
    [self forgetSheet:identifier];
  }
}

- (void)forgetSheet:(NSString *)identifier
{
  // Destroy this React surface while the application factory and JS runtime remain alive.
  self.sheets[identifier].contentViewController = nil;
  [self.sheets removeObjectForKey:identifier];
  [self.sheetParents removeObjectForKey:identifier];
}

// Command-, and every Inbox window's Settings entry points open the one Settings window, or bring
// it forward.
- (void)showSettings:(id)sender
{
  NSWindow *window = self.settingsWindow.window;
  // A menu invocation keeps an open window's request; a new untargeted window starts fresh.
  if (window == nil) self.settingsRequestSerial = @0;
  if ([sender isKindOfClass:NSNumber.class]) self.settingsRequestSerial = sender;
  if (window == nil) {
    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 900, 720)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
        backing:NSBackingStoreBuffered defer:NO];
    window.title = UnwiredNativeText(@"settingsTitle");
    // The glass sidebar holds the window controls; the page title and Command input share their
    // row, which the empty unified toolbar gives its height.
    window.titleVisibility = NSWindowTitleHidden;
    window.titlebarAppearsTransparent = YES;
    window.toolbar = [[NSToolbar alloc] initWithIdentifier:@"settings-toolbar"];
    window.toolbarStyle = NSWindowToolbarStyleUnified;
    window.identifier = @"settings-window";
    window.restorable = NO;
    window.accessibilityIdentifier = window.identifier;
    window.minSize = NSMakeSize(720, 480);
    window.releasedWhenClosed = NO;
    window.delegate = self;
    window.autorecalculatesKeyViewLoop = YES;
    NSView *rootView = [self.reactFactory.rootViewFactory viewWithModuleName:@"UnwiredSettings" initialProperties:@{}];
    rootView.frame = window.contentView.bounds;
    NSViewController *content = [NSViewController new];
    content.view = rootView;
    window.contentViewController = content;
    self.settingsWindow = [[NSWindowController alloc] initWithWindow:window];
    [window center];
    [self.settingsWindow showWindow:self];
    [NSApp addWindowsItem:window title:window.title filename:NO];
  }
  [window deminiaturize:self];
  [window makeKeyAndOrderFront:self];
}

- (void)closeSettings:(id)sender
{
  [self.settingsWindow.window performClose:sender];
}

// Command-K opens the key Inbox window's Command Palette; its JavaScript listens for the window.
- (void)showCommands:(id)sender
{
  NSWindow *window = NSApp.keyWindow;
  if (window.identifier == nil) return;
  [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredOpenCommandPalette" object:window.identifier];
}

// Move to… (V) opens the key Inbox window's Command Palette at Move to…'s folder choice; its
// JavaScript opens it only while the reader offers Move to….
- (void)chooseMoveDestination:(id)sender
{
  [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredOpenCommandPalette" object:NSApp.keyWindow.identifier
                                                  userInfo:@{@"command": @"move"}];
}

// Command-N starts a Draft in the key Inbox window, as its New Message button does; its JavaScript
// listens for the window. Chosen in another window, it first brings an Inbox forward as Show Inbox
// does, or opens one that starts the Draft itself. An open sheet is answered first.
- (void)newMessage:(id)sender
{
  NSWindow *window = NSApp.keyWindow;
  if (window.sheetParent != nil) return;
  if (![window.identifier hasPrefix:@"inbox-window-"]) {
    if (self.inboxWindows.count == 0) {
      [self openWindowWithProfile:nil newMessage:YES draft:nil];
      return;
    }
    [self focusInbox:sender];
    window = self.inboxWindows.firstObject.window;
    if (window.attachedSheet != nil) return;
  }
  [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredNewMessage" object:window.identifier];
}

// Command-P prints the key Inbox window's open message, as More's Print… does; its JavaScript listens
// for the window. A custom action, so a focused text or web view does not print itself instead.
- (void)printMessage:(id)sender
{
  [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredPrint" object:NSApp.keyWindow.identifier];
}

// Command-Return, File's hidden Send, sends the key window's open Draft as its Send button does;
// its JavaScript listens for the window.
- (void)sendDraft:(id)sender
{
  [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredSendDraft" object:NSApp.keyWindow.identifier];
}

// Command-Z undoes the key Inbox window's last organizing action, as its Undo notice does; its
// JavaScript listens for the window.
- (void)undoOrganizing:(id)sender
{
  [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredUndo" object:NSApp.keyWindow.identifier];
}

// Reply (R), Reply All (Shift-R) and Forward (F) respond to the key Inbox window's open message, as
// its reader toolbar buttons do; its JavaScript listens for the window.
- (void)respond:(NSMenuItem *)item
{
  [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredRespond" object:NSApp.keyWindow.identifier
                                                  userInfo:@{@"direction": item.representedObject}];
}

// Whether the window's focus takes typing: a text field, text view or web view (a formatted message
// body or the Draft editor page). It keeps the keys a menu item without a modifier would take.
static BOOL UnwiredTypingFocus(NSWindow *window)
{
  if ([window.firstResponder isKindOfClass:NSText.class]) return YES;
  Class webView = NSClassFromString(@"WKWebView");
  for (NSView *view = (NSView *)window.firstResponder; [view isKindOfClass:NSView.class];
       view = view.superview) {
    if ([view isKindOfClass:webView]) return YES;
  }
  return NO;
}

// Undo is offered only in an Inbox window with no open sheet, never in the sheet itself. A focused
// text field or text view keeps Command-Z: the item is unavailable, so the key reaches the field.
- (BOOL)validateMenuItem:(NSMenuItem *)item
{
  // Select All reaches the app only when no text takes it, and selects messages in an Inbox window
  // with no open sheet.
  if (item.action == @selector(selectAll:)) {
    NSWindow *window = NSApp.keyWindow;
    return [window.identifier hasPrefix:@"inbox-window-"] && window.sheetParent == nil &&
        window.attachedSheet == nil;
  }
  // Move to… is offered in an Inbox window with no open sheet, outside typing.
  if (item.action == @selector(chooseMoveDestination:)) {
    NSWindow *window = NSApp.keyWindow;
    return [window.identifier hasPrefix:@"inbox-window-"] && window.sheetParent == nil &&
        window.attachedSheet == nil && !UnwiredTypingFocus(window);
  }
  // Send is offered in an Inbox or New Message window with no open sheet; the window's Draft sends
  // only while its own Send can.
  if (item.action == @selector(sendDraft:)) {
    NSWindow *window = NSApp.keyWindow;
    return ([window.identifier hasPrefix:@"inbox-window-"] || [window.identifier hasPrefix:@"composer-window-"]) &&
        window.sheetParent == nil && window.attachedSheet == nil;
  }
  // Reply, Reply All, Forward, Archive, Delete, Pin, Next Message and Previous Message are offered
  // in an Inbox window with no open sheet, outside typing (a text field, text view or web view keeps
  // their keys).
  if (item.action == @selector(respond:) || item.action == @selector(organizeMessage:) ||
      item.action == @selector(moveSelection:) || item.action == @selector(extendSelection:)) {
    NSWindow *window = NSApp.keyWindow;
    return [window.identifier hasPrefix:@"inbox-window-"] && window.sheetParent == nil &&
        window.attachedSheet == nil && !UnwiredTypingFocus(window);
  }
  if (item.action == @selector(increaseIndent:) || item.action == @selector(decreaseIndent:)) {
    return UnwiredComposerIndents(UnwiredFocusedComposerBody(), item.action == @selector(increaseIndent:));
  }
  // The zoom items are offered while the main window's reader shows formatted mail, outside a text field.
  if (item.action == @selector(zoomMessage:)) {
    return UnwiredMessageZoomable(NSApp.mainWindow.identifier) &&
        ![NSApp.keyWindow.firstResponder isKindOfClass:NSText.class];
  }
  // All Inboxes, Search and Keyboard Shortcuts are offered in an Inbox window with no open sheet.
  if (item.action == @selector(showAllInboxes:) || item.action == @selector(searchInbox:) ||
      item.action == @selector(showShortcuts:)) {
    NSWindow *window = NSApp.keyWindow;
    return [window.identifier hasPrefix:@"inbox-window-"] && window.sheetParent == nil &&
        window.attachedSheet == nil;
  }
  NSWindow *window = NSApp.keyWindow;
  // Print… is offered while the key Inbox window's reader can print, with no sheet open on it.
  if (item.action == @selector(printMessage:)) {
    return UnwiredMessagePrintable(window.identifier) && window.attachedSheet == nil;
  }
  if (item.action != @selector(undoOrganizing:)) return YES;
  return [window.identifier hasPrefix:@"inbox-window-"] && window.sheetParent == nil &&
      window.attachedSheet == nil && ![window.firstResponder isKindOfClass:NSText.class];
}

// Format › Increase Indent and Decrease Indent nest the focused composer body's selected list
// items, as its Indent and Outdent buttons do; its JavaScript listens for the body. They are
// offered only while that body's selection allows them.
- (void)increaseIndent:(id)sender
{
  [self indentComposer:@"indent"];
}

- (void)decreaseIndent:(id)sender
{
  [self indentComposer:@"outdent"];
}

- (void)indentComposer:(NSString *)direction
{
  NSString *body = UnwiredFocusedComposerBody();
  if (body == nil) return;
  [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredIndent" object:body
                                                  userInfo:@{@"direction": direction}];
}

// Command-R synchronizes the key Inbox window's mailboxes; its JavaScript listens for the window.
- (void)refresh:(id)sender
{
  NSWindow *window = NSApp.keyWindow;
  if (window.identifier == nil) return;
  [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredRefresh" object:window.identifier];
}

// View › Next Message (J) and Previous Message (K) open the message row below or above the key
// Inbox window's selected one; its JavaScript listens for the window.
- (void)moveSelection:(NSMenuItem *)item
{
  [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredMoveSelection" object:NSApp.keyWindow.identifier
                                                  userInfo:@{@"direction": item.representedObject}];
}

// View's hidden Extend Selection (Shift-Down, Shift-Up) selects the message row below or above the
// last one the key Inbox window selected; its JavaScript listens for the window.
- (void)extendSelection:(NSMenuItem *)item
{
  [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredExtendSelection" object:NSApp.keyWindow.identifier
                                                  userInfo:@{@"direction": item.representedObject}];
}

// Edit's hidden Archive (E), Delete (Delete) and Pin (Shift-L) archive, delete, or pin or unpin the
// key Inbox window's open message, as its reader toolbar's buttons do; its JavaScript listens for
// the window.
- (void)organizeMessage:(NSMenuItem *)item
{
  [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredOrganize" object:NSApp.keyWindow.identifier
                                                  userInfo:@{@"direction": item.representedObject}];
}

// Edit › Select All (Command-A), when no text in the key window takes it, selects every message the
// key Inbox window lists, as its list's Select All does; its JavaScript listens for the window.
- (void)selectAll:(id)sender
{
  [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredSelectAll" object:NSApp.keyWindow.identifier];
}

// Command-1, View's hidden All Inboxes, shows All Inboxes in the key Inbox window, as its sidebar
// row does; its JavaScript listens for the window.
- (void)showAllInboxes:(id)sender
{
  [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredAllInboxes" object:NSApp.keyWindow.identifier];
}

// Command-F, Edit's hidden Search, focuses the key Inbox window's search field, as the Command
// Palette's Search command does; its JavaScript listens for the window.
- (void)searchInbox:(id)sender
{
  [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredSearch" object:NSApp.keyWindow.identifier];
}

// Help › Keyboard Shortcuts opens the Keyboard Shortcuts sheet on the key Inbox window.
- (void)showShortcuts:(id)sender
{
  [self openSheetInWindow:NSApp.keyWindow.identifier name:@"shortcuts" width:760 module:@"UnwiredKeyboardShortcuts"
      properties:@{}];
}

// View › Zoom In (Command-+ or Command-=), Zoom Out (Command-−) and Actual Size (Command-0) zoom
// the main window's open message, also while its Message zoom panel is key; its JavaScript listens
// for the window.
- (void)zoomMessage:(NSMenuItem *)item
{
  [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredZoom" object:NSApp.mainWindow.identifier
                                                  userInfo:@{@"direction": item.representedObject}];
}

- (void)focusInbox:(id)sender
{
  if (self.inboxWindows.count == 0) {
    [self newWindow:sender];
    return;
  }
  NSWindow *window = self.inboxWindows.firstObject.window;
  [window deminiaturize:self];
  [window makeKeyAndOrderFront:self];
}

- (void)nextWindow:(id)sender
{
  if (self.inboxWindows.count == 0) return;
  NSUInteger index = [self.inboxWindows indexOfObjectPassingTest:
      ^BOOL(NSWindowController *controller, NSUInteger index, BOOL *stop) {
        return controller.window == NSApp.keyWindow;
      }];
  NSUInteger next = index == NSNotFound ? 0 : (index + 1) % self.inboxWindows.count;
  NSWindow *window = self.inboxWindows[next].window;
  [window deminiaturize:self];
  [window makeKeyAndOrderFront:self];
}

- (BOOL)windowShouldClose:(NSWindow *)window
{
  if (!UnwiredCloseGuarded(window.identifier)) return YES;
  // Quit closes guarded windows one by one; their composers keep their Drafts where they are.
  [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredWindowShouldClose" object:window.identifier
      userInfo:@{@"quitting": @([self.quittingWindow isEqualToString:window.identifier])}];
  return NO;
}

// Quit advances through guarded windows only after each composer allows closing.
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender
{
  NSString *guarded = UnwiredGuardedWindow();
  if (guarded == nil) return NSTerminateNow;
  self.quittingWindow = guarded;
  for (NSWindow *window in NSApp.windows) {
    if ([window.identifier isEqualToString:guarded]) {
      [window deminiaturize:self];
      [window makeKeyAndOrderFront:self];
      [window performClose:self];
    }
  }
  return NSTerminateCancel;
}

- (void)cancelWindowClose:(NSNotification *)notification
{
  if ([self.quittingWindow isEqualToString:notification.object]) self.quittingWindow = nil;
}

- (NSString *)takeMailLink:(NSString *)identifier
{
  NSString *link = self.mailLinks[identifier];
  [self.mailLinks removeObjectForKey:identifier];
  return link;
}

- (void)windowWillClose:(NSNotification *)notification
{
  NSWindow *window = notification.object;
  // Also retire a sheet still waiting for its React content's first layout.
  for (NSString *identifier in self.sheetParents.allKeys) {
    if (self.sheetParents[identifier] != window) continue;
    NSWindow *sheet = self.sheets[identifier];
    if (sheet.sheetParent != nil) [sheet.sheetParent endSheet:sheet];
    [self forgetSheet:identifier];
  }
  [NSApp removeWindowsItem:window];
  [self.mailLinks removeObjectForKey:window.identifier];
  // Windows still open at Quit keep these, so the windows macOS restores keep their Profile and place.
  UnwiredRecordWindowProfile(window.identifier, nil);
  [self.windowPlaces removeObjectForKey:window.identifier];
  if (window == self.settingsWindow.window) {
    NSNumber *closedRequestSerial = self.settingsRequestSerial;
    self.settingsWindow = nil;
    self.settingsRequestSerial = nil;
    [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredSettingsClosed" object:closedRequestSerial];
    window.contentViewController = nil;
    return;
  }
  NSIndexSet *closed = [self.inboxWindows indexesOfObjectsPassingTest:
      ^BOOL(NSWindowController *controller, NSUInteger index, BOOL *stop) {
        return controller.window == window;
      }];
  [self.inboxWindows removeObjectsAtIndexes:closed];
  [self.composerWindows removeObjectsAtIndexes:[self.composerWindows indexesOfObjectsPassingTest:
      ^BOOL(NSWindowController *controller, NSUInteger index, BOOL *stop) {
        return controller.window == window;
      }]];
  // Destroy this React surface while the application factory and JS runtime remain alive.
  window.contentViewController = nil;
  [self recordLifecycle:@"window-close"];
  if ([self.quittingWindow isEqualToString:window.identifier]) {
    self.quittingWindow = nil;
    // The original termination request must finish returning Cancel before retrying.
    dispatch_async(dispatch_get_main_queue(), ^{ [NSApp terminate:self]; });
  }
}

- (void)windowDidBecomeKey:(NSNotification *)notification
{
  [self recordLifecycle:@"window-focus"];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender
{
  return NO;
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)visible
{
  [self focusInbox:sender];
  return YES;
}

- (void)applicationWillTerminate:(NSNotification *)notification
{
#if UNWIRED_NATIVE_TESTING
  [self.workTimer invalidate];
  if (self.stallProbe) dispatch_source_cancel(self.stallProbe);
  [self.frameLink invalidate];
#endif
  [self recordLifecycle:@"quit"];
}

- (void)updateLanguage:(NSNotification *)notification
{
  if (!NSThread.isMainThread) {
    dispatch_async(dispatch_get_main_queue(), ^{ [self updateLanguage:notification]; });
    return;
  }
  [self installMenus];
  for (NSWindowController *controller in self.inboxWindows) {
    NSWindow *window = controller.window;
    NSString *number = [window.identifier substringFromIndex:@"inbox-window-".length];
    window.title = [UnwiredNativeText(@"windowTitle") stringByReplacingOccurrencesOfString:@"{{number}}" withString:number];
    [NSApp addWindowsItem:window title:window.title filename:NO];
  }
  for (NSWindowController *controller in self.composerWindows) {
    controller.window.title = UnwiredNativeText(@"newMessageTitle");
    [NSApp addWindowsItem:controller.window title:controller.window.title filename:NO];
  }
  NSWindow *settings = self.settingsWindow.window;
  if (settings != nil) {
    settings.title = UnwiredNativeText(@"settingsTitle");
    [NSApp addWindowsItem:settings title:settings.title filename:NO];
  }
}

- (void)installMenus
{
  NSMenu *main = [NSMenu new];
  NSMenuItem *appItem = [main addItemWithTitle:UnwiredNativeText(@"app") action:nil keyEquivalent:@""];
  NSMenu *app = [[NSMenu alloc] initWithTitle:UnwiredNativeText(@"app")];
  appItem.submenu = app;
  NSMenuItem *settings = [app addItemWithTitle:UnwiredNativeText(@"settings") action:@selector(showSettings:) keyEquivalent:@","];
  settings.target = self;
  [app addItem:[NSMenuItem separatorItem]];
  [app addItemWithTitle:UnwiredNativeText(@"hide") action:@selector(hide:) keyEquivalent:@"h"];
  [app addItem:[NSMenuItem separatorItem]];
  [app addItemWithTitle:UnwiredNativeText(@"quit") action:@selector(terminate:) keyEquivalent:@"q"];

  NSMenuItem *fileItem = [main addItemWithTitle:UnwiredNativeText(@"file") action:nil keyEquivalent:@""];
  NSMenu *file = [[NSMenu alloc] initWithTitle:UnwiredNativeText(@"file")];
  fileItem.submenu = file;
  NSMenuItem *newMessage = [file addItemWithTitle:UnwiredNativeText(@"newMessage") action:@selector(newMessage:) keyEquivalent:@"n"];
  newMessage.target = self;
  NSMenuItem *newItem = [file addItemWithTitle:UnwiredNativeText(@"newWindow") action:@selector(newWindow:) keyEquivalent:@"n"];
  newItem.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
  newItem.target = self;
  // Reply (R), Reply All (Shift-R) and Forward (F) are hidden: the approved menu frames draw none,
  // and the Keyboard Shortcuts sheet lists them. Without a modifier they are
  // offered only outside typing: see validateMenuItem:.
  for (NSArray<NSString *> *response in @[@[@"reply", @"r"], @[@"replyAll", @"R"], @[@"forward", @"f"]]) {
    NSMenuItem *item = [file addItemWithTitle:UnwiredNativeText(response[0]) action:@selector(respond:) keyEquivalent:response[1]];
    item.keyEquivalentModifierMask = 0;
    item.target = self;
    item.representedObject = response[0];
    item.hidden = YES;
    item.allowsKeyEquivalentWhenHidden = YES;
  }
  [file addItemWithTitle:UnwiredNativeText(@"closeWindow") action:@selector(performClose:) keyEquivalent:@"w"];
  [file addItem:[NSMenuItem separatorItem]];
  NSMenuItem *print = [file addItemWithTitle:UnwiredNativeText(@"print") action:@selector(printMessage:) keyEquivalent:@"p"];
  print.target = self;
  // Send (Command-Return) is hidden: the approved menu frames draw none, and the Keyboard Shortcuts
  // sheet lists it.
  NSMenuItem *send = [file addItemWithTitle:UnwiredNativeText(@"send") action:@selector(sendDraft:) keyEquivalent:@"\r"];
  send.target = self;
  send.hidden = YES;
  send.allowsKeyEquivalentWhenHidden = YES;

  NSMenuItem *editItem = [main addItemWithTitle:UnwiredNativeText(@"edit") action:nil keyEquivalent:@""];
  NSMenu *edit = [[NSMenu alloc] initWithTitle:UnwiredNativeText(@"edit")];
  editItem.submenu = edit;
  // Undo is the Inbox's organizing Undo, never a text field's: the native undo stack goes stale
  // when JavaScript sets a field's text and would corrupt it.
  NSMenuItem *undo = [edit addItemWithTitle:UnwiredNativeText(@"undo") action:@selector(undoOrganizing:) keyEquivalent:@"z"];
  undo.target = self;
  [edit addItem:[NSMenuItem separatorItem]];
  // AppKit sends text fields these key equivalents only through menu items.
  [edit addItemWithTitle:UnwiredNativeText(@"cut") action:@selector(cut:) keyEquivalent:@"x"];
  [edit addItemWithTitle:UnwiredNativeText(@"copy") action:@selector(copy:) keyEquivalent:@"c"];
  [edit addItemWithTitle:UnwiredNativeText(@"paste") action:@selector(paste:) keyEquivalent:@"v"];
  [edit addItemWithTitle:UnwiredNativeText(@"selectAll") action:@selector(selectAll:) keyEquivalent:@"a"];
  // Archive (E), Delete (Delete) and Pin (Shift-L) are hidden: the approved menu frames draw none,
  // and the Keyboard Shortcuts sheet lists them. They carry no Command, so
  // they are offered only outside text: see validateMenuItem:.
  NSString *backspace = [NSString stringWithFormat:@"%C", (unichar)NSBackspaceCharacter];
  for (NSArray *organize in @[@[@"archive", @"e", @0], @[@"delete", backspace, @0],
                              @[@"pin", @"l", @(NSEventModifierFlagShift)]]) {
    NSMenuItem *item = [edit addItemWithTitle:UnwiredNativeText(organize[0]) action:@selector(organizeMessage:)
                                keyEquivalent:organize[1]];
    item.keyEquivalentModifierMask = [organize[2] unsignedIntegerValue];
    item.target = self;
    item.representedObject = [organize[0] isEqualToString:@"delete"] ? @"trash" : organize[0];
    item.hidden = YES;
    item.allowsKeyEquivalentWhenHidden = YES;
  }
  // Search (Command-F) and View's All Inboxes (Command-1) are hidden: the approved menu frames
  // draw neither, and the Keyboard Shortcuts sheet lists them.
  NSMenuItem *search = [edit addItemWithTitle:UnwiredNativeText(@"search") action:@selector(searchInbox:) keyEquivalent:@"f"];
  search.target = self;
  search.hidden = YES;
  search.allowsKeyEquivalentWhenHidden = YES;

  NSMenuItem *formatItem = [main addItemWithTitle:UnwiredNativeText(@"format") action:nil keyEquivalent:@""];
  NSMenu *format = [[NSMenu alloc] initWithTitle:UnwiredNativeText(@"format")];
  formatItem.submenu = format;
  NSMenuItem *increase = [format addItemWithTitle:UnwiredNativeText(@"increaseIndent") action:@selector(increaseIndent:) keyEquivalent:@"]"];
  increase.target = self;
  NSMenuItem *decrease = [format addItemWithTitle:UnwiredNativeText(@"decreaseIndent") action:@selector(decreaseIndent:) keyEquivalent:@"["];
  decrease.target = self;

  NSMenuItem *viewItem = [main addItemWithTitle:UnwiredNativeText(@"view") action:nil keyEquivalent:@""];
  NSMenu *view = [[NSMenu alloc] initWithTitle:UnwiredNativeText(@"view")];
  viewItem.submenu = view;
  NSMenuItem *commands = [view addItemWithTitle:UnwiredNativeText(@"commands") action:@selector(showCommands:) keyEquivalent:@"k"];
  commands.target = self;
  // Move to… (V) is hidden: the approved menu frames draw none, and the Keyboard Shortcuts sheet
  // lists it. Without a modifier it is offered only outside typing: see
  // validateMenuItem:.
  NSMenuItem *move = [view addItemWithTitle:UnwiredNativeText(@"moveTo") action:@selector(chooseMoveDestination:) keyEquivalent:@"v"];
  move.keyEquivalentModifierMask = 0;
  move.target = self;
  move.hidden = YES;
  move.allowsKeyEquivalentWhenHidden = YES;
  NSMenuItem *refresh = [view addItemWithTitle:UnwiredNativeText(@"refresh") action:@selector(refresh:) keyEquivalent:@"r"];
  refresh.target = self;
  NSMenuItem *allInboxes = [view addItemWithTitle:UnwiredNativeText(@"allInboxes") action:@selector(showAllInboxes:) keyEquivalent:@"1"];
  allInboxes.target = self;
  allInboxes.hidden = YES;
  allInboxes.allowsKeyEquivalentWhenHidden = YES;
  [view addItem:[NSMenuItem separatorItem]];
  // J and K carry no modifier, so they are offered only outside text: see validateMenuItem:.
  for (NSArray<NSString *> *move in @[@[@"nextMessage", @"j", @"next"], @[@"previousMessage", @"k", @"previous"]]) {
    NSMenuItem *item = [view addItemWithTitle:UnwiredNativeText(move[0]) action:@selector(moveSelection:) keyEquivalent:move[1]];
    item.keyEquivalentModifierMask = 0;
    item.target = self;
    item.representedObject = move[2];
  }
  // Extend Selection (Shift-Down, Shift-Up) is hidden: the approved menu frames draw none, and the
  // Keyboard Shortcuts sheet lists it. It is offered only outside typing: see
  // validateMenuItem:.
  for (NSArray *extend in @[@[@(NSDownArrowFunctionKey), @"next"], @[@(NSUpArrowFunctionKey), @"previous"]]) {
    NSString *key = [NSString stringWithFormat:@"%C", (unichar)[extend[0] unsignedShortValue]];
    NSMenuItem *item = [view addItemWithTitle:UnwiredNativeText(@"extendSelection") action:@selector(extendSelection:) keyEquivalent:key];
    item.keyEquivalentModifierMask = NSEventModifierFlagShift;
    item.target = self;
    item.representedObject = extend[1];
    item.hidden = YES;
    item.allowsKeyEquivalentWhenHidden = YES;
  }
  [view addItem:[NSMenuItem separatorItem]];
  // A hidden Zoom In takes Command-=, the same key without Shift.
  NSArray<NSArray<NSString *> *> *zooms = @[@[@"zoomIn", @"+", @"in"], @[@"zoomIn", @"=", @"in"],
                                           @[@"zoomOut", @"-", @"out"], @[@"actualSize", @"0", @"actual"]];
  for (NSArray<NSString *> *zoom in zooms) {
    NSMenuItem *item = [view addItemWithTitle:UnwiredNativeText(zoom[0]) action:@selector(zoomMessage:) keyEquivalent:zoom[1]];
    item.target = self;
    item.representedObject = zoom[2];
    item.hidden = [zoom[1] isEqualToString:@"="];
    item.allowsKeyEquivalentWhenHidden = item.hidden;
  }

  NSMenuItem *windowItem = [main addItemWithTitle:UnwiredNativeText(@"window") action:nil keyEquivalent:@""];
  NSMenu *windows = [[NSMenu alloc] initWithTitle:UnwiredNativeText(@"window")];
  windowItem.submenu = windows;
  // Command-0 is Actual Size, as in Safari and Preview.
  NSMenuItem *focus = [windows addItemWithTitle:UnwiredNativeText(@"showInbox") action:@selector(focusInbox:) keyEquivalent:@"0"];
  focus.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
  focus.target = self;
  [windows addItemWithTitle:UnwiredNativeText(@"minimize") action:@selector(performMiniaturize:) keyEquivalent:@"m"];
  NSMenuItem *next = [windows addItemWithTitle:UnwiredNativeText(@"nextWindow") action:@selector(nextWindow:) keyEquivalent:@"`"];
  next.target = self;
  [windows addItem:[NSMenuItem separatorItem]];
  NSMenuItem *helpItem = [main addItemWithTitle:UnwiredNativeText(@"help") action:nil keyEquivalent:@""];
  NSMenu *help = [[NSMenu alloc] initWithTitle:UnwiredNativeText(@"help")];
  helpItem.submenu = help;
  NSMenuItem *shortcuts = [help addItemWithTitle:UnwiredNativeText(@"keyboardShortcuts") action:@selector(showShortcuts:) keyEquivalent:@""];
  shortcuts.target = self;

  NSApp.mainMenu = main;
  NSApp.windowsMenu = windows;
  // An off-menu Help menu keeps AppKit from adding its Search field, which the approved Help menu
  // frame does not draw.
  NSApp.helpMenu = [NSMenu new];
}

#if UNWIRED_NATIVE_TESTING
// Records each main-thread stall of 100 ms or longer: a background clock asks the main queue every
// 10 ms and measures how long the answer took. `uptime` is when it asked, on CLOCK_UPTIME_RAW.
// Also records each primary mouse press and release, key press, focused text edit and its draw.
- (void)watchMainThread
{
  if (NSProcessInfo.processInfo.environment[@"UNWIRED_LIFECYCLE_PATH"].length == 0) return;
  dispatch_queue_t queue = dispatch_queue_create("dev.unwired.stall-probe", DISPATCH_QUEUE_SERIAL);
  self.stallProbe = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
  dispatch_source_set_timer(self.stallProbe, DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC, NSEC_PER_MSEC);
  __block BOOL asking = NO;
  __weak AppDelegate *weakSelf = self;
  dispatch_source_set_event_handler(self.stallProbe, ^{
    if (asking) return;
    asking = YES;
    uint64_t asked = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    dispatch_async(dispatch_get_main_queue(), ^{
      double waited = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - asked) / 1e6;
      if (waited >= 100) {
        [weakSelf recordLifecycle:@"stall" extra:@{@"milliseconds": @(waited), @"uptime": @(asked / 1e6)}];
      }
      dispatch_async(queue, ^{ asking = NO; });
    });
  });
  dispatch_resume(self.stallProbe);
  // Timing journeys measure from the input itself; the event's timestamp is on the same clock.
  [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskLeftMouseUp
      handler:^NSEvent *(NSEvent *event) {
    [weakSelf followFrames];
    [weakSelf recordLifecycle:event.type == NSEventTypeLeftMouseDown ? @"mouse-down" : @"mouse-up"
        extra:@{@"uptime": @(event.timestamp * 1000)}];
    return event;
  }];
  // Typing journeys measure from each key press, against its display's frame interval, to the edit
  // that shows its result in the focused text view: the text and each UTF-16 unit's marks as a
  // digit, bold 1 + italic 2 + underline 4.
  [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
    [weakSelf followFrames];
    NSScreen *screen = NSApp.keyWindow.screen ?: NSScreen.mainScreen;
    [weakSelf recordLifecycle:@"key-down" extra:@{@"uptime": @(event.timestamp * 1000),
        @"milliseconds": @(1000.0 / MAX(screen.maximumFramesPerSecond, 1))}];
    return event;
  }];
  [NSNotificationCenter.defaultCenter addObserverForName:NSTextStorageDidProcessEditingNotification
      object:nil queue:nil usingBlock:^(NSNotification *notification) {
    double edited = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6;
    NSTextStorage *storage = notification.object;
    NSTextView *view = (NSTextView *)NSApp.keyWindow.firstResponder;
    if (![view isKindOfClass:NSTextView.class] || view.isFieldEditor || view.textStorage != storage) return;
    NSMutableString *marks = [NSMutableString stringWithCapacity:storage.length];
    [storage enumerateAttributesInRange:NSMakeRange(0, storage.length) options:0
        usingBlock:^(NSDictionary<NSAttributedStringKey, id> *attributes, NSRange range, BOOL *stop) {
      NSFontDescriptorSymbolicTraits traits = [attributes[NSFontAttributeName] fontDescriptor].symbolicTraits;
      int mark = (traits & NSFontDescriptorTraitBold ? 1 : 0) | (traits & NSFontDescriptorTraitItalic ? 2 : 0)
          | ([attributes[NSUnderlineStyleAttributeName] integerValue] != 0 ? 4 : 0);
      for (NSUInteger unit = 0; unit < range.length; unit++) [marks appendFormat:@"%d", mark];
    }];
    [weakSelf recordLifecycle:@"text-edit" extra:@{@"uptime": @(edited), @"text": storage.string.copy, @"marks": marks}];
    weakSelf.editedText = view;
    static dispatch_once_t hooked;
    dispatch_once(&hooked, ^{ [weakSelf recordDrawsOf:view.class]; });
  }];
}

// Display frame starts on the same clock, so a journey can place each draw in its frame.
- (void)followFrames
{
  if (self.frameLink != nil) return;
  NSScreen *screen = NSApp.keyWindow.screen ?: NSScreen.mainScreen;
  self.frameLink = [screen displayLinkWithTarget:self selector:@selector(recordFrame:)];
  [self.frameLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)recordFrame:(CADisplayLink *)link
{
  self.frameStart = link.timestamp * 1000;
  self.frameInterval = (link.targetTimestamp - link.timestamp) * 1000;
}

// Records the end of the edited text view's first draw after each edit, with a recent frame start.
// AppKit posts nothing when a view draws, and text view edits leave needsDisplay unset, so this
// wraps the text view class's drawRect:.
- (void)recordDrawsOf:(Class)textClass
{
  __weak AppDelegate *weakSelf = self;
  __block IMP draw = NULL;
  draw = method_setImplementation(class_getInstanceMethod(textClass, @selector(drawRect:)),
      imp_implementationWithBlock(^(NSTextView *view, NSRect dirty) {
    ((void (*)(id, SEL, NSRect))draw)(view, @selector(drawRect:), dirty);
    AppDelegate *owner = weakSelf;
    if (view != owner.editedText) return;
    owner.editedText = nil;
    [owner recordLifecycle:@"text-drawn" extra:@{@"uptime": @(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6),
        @"frameStart": @(owner.frameStart), @"milliseconds": @(owner.frameInterval)}];
  }));
}

// UnwiredCommands.m: the selection-change journey times the mounts of each window's surface.
- (void)observeMounts:(id<RCTSurfacePresenterObserver>)observer
{
  [self.reactFactory.rootViewFactory.reactHost.surfacePresenter addObserver:observer];
}
#endif

- (void)recordLifecycle:(NSString *)event
{
  [self recordLifecycle:event extra:nil];
}

- (void)recordLifecycle:(NSString *)event extra:(NSDictionary *)extra
{
  if (![event isEqualToString:@"work"]) {
    os_log_info(OS_LOG_DEFAULT, "Mac lifecycle %{public}@ windows=%lu", event, (unsigned long)self.inboxWindows.count);
  }
#if UNWIRED_NATIVE_TESTING
  NSString *path = NSProcessInfo.processInfo.environment[@"UNWIRED_LIFECYCLE_PATH"];
  if (path.length == 0) return;
  NSMutableDictionary *record = [@{@"event": event, @"pid": @(NSProcessInfo.processInfo.processIdentifier),
      @"session": self.sessionID ?: @"starting", @"windows": @(self.inboxWindows.count), @"workTicks": @(self.workTicks)} mutableCopy];
  [record addEntriesFromDictionary:extra ?: @{}];
  NSData *data = [NSJSONSerialization dataWithJSONObject:record options:0 error:nil];
  NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
  if (handle == nil) return;
  [handle seekToEndOfFile];
  [handle writeData:data];
  [handle writeData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
  [handle closeFile];
#endif
}
@end
