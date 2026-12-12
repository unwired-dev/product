#import <React/RCTUtils.h>
#import <React/RCTView.h>
#import <React/RCTViewManager.h>

#import "UnwiredBridgeValues.h"

// SF Symbols for both hosts and the Mac's Liquid Glass; the hosts target iOS and macOS 27.
#if TARGET_OS_OSX
#import <AppKit/AppKit.h>
#import <AuthenticationServices/AuthenticationServices.h>

typedef NSView UnwiredPlatformView;

// Core React Native modal accessibility properties are not implemented on Mac.
@interface UnwiredModalBackgroundView : RCTView
@property (nonatomic) BOOL accessibilityElementsHidden;
@end

@implementation UnwiredModalBackgroundView
- (void)setAccessibilityElementsHidden:(BOOL)hidden
{
  if (_accessibilityElementsHidden == hidden) return;
  _accessibilityElementsHidden = hidden;
  NSAccessibilityPostNotification(self, NSAccessibilityLayoutChangedNotification);
}
- (BOOL)isAccessibilityElement
{
  return self.accessibilityElementsHidden ? NO : [super isAccessibilityElement];
}
- (NSArray *)accessibilityChildren
{
  return self.accessibilityElementsHidden ? @[] : [super accessibilityChildren];
}
- (id)accessibilityHitTest:(NSPoint)point
{
  return self.accessibilityElementsHidden ? nil : [super accessibilityHitTest:point];
}
// Fabric frames this hosted view to its content box but lays its children out from the border
// box, so padding and borders would offset them twice. Fill the host instead.
- (void)setFrame:(NSRect)frame
{
  [super setFrame:self.superview ? self.superview.bounds : frame];
}
@end

@interface UnwiredModalBackgroundManager : RCTViewManager
@end

@implementation UnwiredModalBackgroundManager
RCT_EXPORT_MODULE(UnwiredModalBackground)
RCT_EXPORT_VIEW_PROPERTY(accessibilityElementsHidden, BOOL)
- (RCTView *)view { return [UnwiredModalBackgroundView new]; }
@end

// A symbol at its point size, as Apple draws toolbar symbols, with unusually large glyphs such as
// envelope.open or xmark.bin held to 1.25× that size, so a toolbar's icons read as one size.
// Monochrome draws every layer in the tint, as the frames draw symbols whose default is hierarchical.
static NSImage *UnwiredSymbolImage(NSString *name, CGFloat size, NSFontWeight weight, BOOL monochrome)
{
  NSImageSymbolConfiguration *configuration =
      [NSImageSymbolConfiguration configurationWithPointSize:size weight:weight];
  if (monochrome) {
    configuration = [configuration
        configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationPreferringMonochrome]];
  }
  NSImage *image = [[NSImage imageWithSystemSymbolName:name accessibilityDescription:nil]
      imageWithSymbolConfiguration:configuration];
  CGFloat largest = MAX(image.size.width, image.size.height);
  CGFloat limit = size * 1.25;
  if (largest > limit) {
    image.size = NSMakeSize(image.size.width * limit / largest, image.size.height * limit / largest);
  }
  return image;
}

@interface UnwiredSymbolView : NSImageView
@property (nonatomic, copy) NSString *name;
@property (nonatomic) CGFloat size;
@property (nonatomic, copy) NSString *symbolScale;
@property (nonatomic) BOOL semibold;
@property (nonatomic) BOOL light;
@property (nonatomic) BOOL monochrome;
@property (nonatomic, strong) NSColor *color;
@end

@implementation UnwiredSymbolView
- (instancetype)initWithFrame:(NSRect)frame
{
  if ((self = [super initWithFrame:frame])) {
    self.imageScaling = NSImageScaleNone;
    self.imageAlignment = NSImageAlignCenter;
    // AppKit reads the image through its cell, which would otherwise name the symbol.
    self.cell.accessibilityElement = NO;
  }
  return self;
}
- (void)setName:(NSString *)name { _name = [name copy]; [self render]; }
- (void)setSize:(CGFloat)size { _size = size; [self render]; }
- (void)setSymbolScale:(NSString *)symbolScale { _symbolScale = [symbolScale copy]; [self render]; }
- (void)setSemibold:(BOOL)semibold { _semibold = semibold; [self render]; }
- (void)setLight:(BOOL)light { _light = light; [self render]; }
- (void)setMonochrome:(BOOL)monochrome { _monochrome = monochrome; [self render]; }
- (void)setColor:(NSColor *)color { _color = color; self.contentTintColor = color; }
- (void)render
{
  self.image = self.name == nil ? nil
      : UnwiredSymbolImage(self.name, self.size, self.semibold ? NSFontWeightSemibold
                                                  : self.light ? NSFontWeightLight : NSFontWeightRegular,
                           self.monochrome);
}
@end

@interface UnwiredGlassView : NSGlassEffectView
@end

@implementation UnwiredGlassView
@end

// The system Sign in with Apple button, black in Light and white in Dark per Apple's button styles.
// Its style is fixed at creation, so an appearance change replaces it. Remove this view when React
// Native macOS or a maintained package offers the button with an enabled state and both styles.
@interface UnwiredAppleIDButtonView : NSView
@property (nonatomic) BOOL enabled;
@property (nonatomic, copy) RCTDirectEventBlock onPress;
@end

@implementation UnwiredAppleIDButtonView {
  ASAuthorizationAppleIDButton *_button;
  BOOL _dark;
}
- (instancetype)initWithFrame:(NSRect)frame
{
  if ((self = [super initWithFrame:frame])) {
    _enabled = YES;
    [self render];
  }
  return self;
}
- (void)setEnabled:(BOOL)enabled { _enabled = enabled; _button.enabled = enabled; }
- (void)viewDidChangeEffectiveAppearance
{
  [super viewDidChangeEffectiveAppearance];
  [self render];
}
- (void)render
{
  BOOL dark = [[self.effectiveAppearance bestMatchFromAppearancesWithNames:@[
    NSAppearanceNameAqua, NSAppearanceNameDarkAqua
  ]] isEqualToString:NSAppearanceNameDarkAqua];
  if (_button != nil && dark == _dark) return;
  _dark = dark;
  ASAuthorizationAppleIDButton *button = [ASAuthorizationAppleIDButton
      buttonWithType:ASAuthorizationAppleIDButtonTypeSignIn
               style:dark ? ASAuthorizationAppleIDButtonStyleWhite : ASAuthorizationAppleIDButtonStyleBlack];
  button.cornerRadius = 6;
  button.enabled = self.enabled;
  button.target = self;
  button.action = @selector(press);
  button.frame = self.bounds;
  button.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  if (_button == nil) {
    [self addSubview:button];
  } else {
    [self replaceSubview:_button with:button];
  }
  _button = button;
}
- (void)press
{
  if (self.onPress) self.onPress(@{});
}
@end

// A push button that AppKit draws, presses and focuses. A focus colour replaces the system focus
// ring, as Dark's accent/ink does.
@interface UnwiredFocusButton : NSButton
@property (nonatomic, copy) NSColor *focusColor;
@end

@implementation UnwiredFocusButton
- (void)setFocusColor:(NSColor *)focusColor
{
  _focusColor = [focusColor copy];
  self.focusRingType = focusColor == nil ? NSFocusRingTypeDefault : NSFocusRingTypeNone;
  [self showFocus:self.window.firstResponder == self];
}
- (BOOL)becomeFirstResponder
{
  BOOL became = [super becomeFirstResponder];
  if (became) [self showFocus:YES];
  return became;
}
- (BOOL)resignFirstResponder
{
  BOOL resigned = [super resignFirstResponder];
  if (resigned) [self showFocus:NO];
  return resigned;
}
- (void)showFocus:(BOOL)focused
{
  self.layer.cornerRadius = NSHeight(self.bounds) / 2;
  self.layer.borderWidth = focused && self.focusColor != nil ? 3 : 0;
  self.layer.borderColor = self.focusColor.CGColor;
}
@end

// The push button inside a plain view, so that React Native's wrapper stays out of accessibility and
// VoiceOver reaches only the button. A tint is the bezel colour of a primary or brand button, whose
// title is semibold. React Native macOS 0.83.0's Button is a TouchableOpacity; remove this view when
// React Native macOS offers an NSButton.
@interface UnwiredPushButtonView : NSView
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSColor *tint;
@property (nonatomic, copy) NSColor *textColor;
@property (nonatomic, copy) NSColor *focusColor;
@property (nonatomic) BOOL destructive;
@property (nonatomic) BOOL enabled;
@property (nonatomic) BOOL returnKey;
@property (nonatomic) BOOL escapeKey;
@property (nonatomic) BOOL backKey;
@property (nonatomic, copy) NSString *symbol;
@property (nonatomic, copy) NSString *help;
@property (nonatomic, copy) RCTDirectEventBlock onPress;
@end

@implementation UnwiredPushButtonView {
  UnwiredFocusButton *_button;
}
- (instancetype)initWithFrame:(NSRect)frame
{
  if ((self = [super initWithFrame:frame])) {
    _enabled = YES;
    _button = [UnwiredFocusButton new];
    _button.bezelStyle = NSBezelStylePush;
    _button.controlSize = NSControlSizeLarge;
    // A rounded rectangle, as the frames draw every push button, rather than the large size's capsule.
    _button.borderShape = NSControlBorderShapeRoundedRectangle;
    _button.wantsLayer = YES;
    _button.target = self;
    _button.action = @selector(press);
    _button.frame = self.bounds;
    _button.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self addSubview:_button];
  }
  return self;
}
// React Native forwards its accessibility props here, and its wrapper reports what this view does.
- (BOOL)isAccessibilityElement { return NO; }
- (void)setText:(NSString *)text { _text = [text copy]; [self render]; }
- (void)setLabel:(NSString *)label { _label = [label copy]; _button.accessibilityLabel = label; }
// The tooltip, which VoiceOver reads as the button's help.
- (void)setHelp:(NSString *)help
{
  _help = [help copy];
  _button.toolTip = help;
  _button.accessibilityHelp = help;
}
- (void)setTint:(NSColor *)tint { _tint = [tint copy]; [self render]; }
- (void)setTextColor:(NSColor *)textColor { _textColor = [textColor copy]; [self render]; }
- (void)setFocusColor:(NSColor *)focusColor { _focusColor = [focusColor copy]; _button.focusColor = focusColor; }
- (void)setDestructive:(BOOL)destructive { _destructive = destructive; _button.hasDestructiveAction = destructive; }
- (void)setEnabled:(BOOL)enabled { _enabled = enabled; [self render]; }
// Return presses the window's default button when the focused view does not take the key itself.
- (void)setReturnKey:(BOOL)returnKey { _returnKey = returnKey; [self updateKeyEquivalent]; }
// Escape presses a sheet's Cancel button.
- (void)setEscapeKey:(BOOL)escapeKey { _escapeKey = escapeKey; [self updateKeyEquivalent]; }
// Command-[ presses a detail's Back wherever focus is in its window.
- (void)setBackKey:(BOOL)backKey { _backKey = backKey; [self updateKeyEquivalent]; }
// From every key, because React Native sets the properties in no fixed order.
- (void)updateKeyEquivalent
{
  _button.keyEquivalent = self.backKey ? @"[" : self.returnKey ? @"\r" : self.escapeKey ? @"\033" : @"";
  _button.keyEquivalentModifierMask = self.backKey ? NSEventModifierFlagCommand : 0;
}
// A symbol in place of the title, on a circle.
- (void)setSymbol:(NSString *)symbol { _symbol = [symbol copy]; [self render]; }
- (void)render
{
  _button.enabled = self.enabled;
  _button.bezelColor = self.tint;
  _button.tintProminence = self.tint ? NSTintProminencePrimary : NSTintProminenceAutomatic;
  if (self.symbol.length > 0) {
    _button.borderShape = NSControlBorderShapeCircle;
    _button.imagePosition = NSImageOnly;
    _button.image = [[NSImage imageWithSystemSymbolName:self.symbol accessibilityDescription:nil]
        imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:11 weight:NSFontWeightMedium]];
    _button.contentTintColor = self.textColor;
    return;
  }
  NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
  paragraph.alignment = NSTextAlignmentCenter;
  NSColor *color = self.textColor ?: NSColor.controlTextColor;
  _button.attributedTitle = [[NSAttributedString alloc]
      initWithString:self.text ?: @""
          attributes:@{
            NSFontAttributeName : [NSFont systemFontOfSize:13
                                                     weight:self.tint ? NSFontWeightSemibold : NSFontWeightRegular],
            NSForegroundColorAttributeName : self.enabled ? color : [color colorWithAlphaComponent:0.4],
            NSParagraphStyleAttributeName : paragraph,
          }];
}
- (void)press
{
  if (self.onPress) self.onPress(@{});
}
@end
#else
#import <UIKit/UIKit.h>

typedef UIView UnwiredPlatformView;

@interface UnwiredSymbolView : UIImageView
@property (nonatomic, copy) NSString *name;
@property (nonatomic) CGFloat size;
@property (nonatomic, copy) NSString *symbolScale;
@property (nonatomic) BOOL semibold;
@property (nonatomic) BOOL light;
@property (nonatomic) BOOL monochrome;
@property (nonatomic, strong) UIColor *color;
@end

@implementation UnwiredSymbolView
- (instancetype)initWithFrame:(CGRect)frame
{
  if ((self = [super initWithFrame:frame])) {
    self.contentMode = UIViewContentModeCenter;
  }
  return self;
}
- (void)setName:(NSString *)name { _name = [name copy]; [self render]; }
- (void)setSize:(CGFloat)size { _size = size; [self render]; }
- (void)setSymbolScale:(NSString *)symbolScale { _symbolScale = [symbolScale copy]; [self render]; }
- (void)setSemibold:(BOOL)semibold { _semibold = semibold; [self render]; }
- (void)setLight:(BOOL)light { _light = light; [self render]; }
- (void)setMonochrome:(BOOL)monochrome { _monochrome = monochrome; [self render]; }
- (void)setColor:(UIColor *)color { _color = color; self.tintColor = color; }
- (void)render
{
  NSDictionary<NSString *, NSNumber *> *scales = @{
    @"small" : @(UIImageSymbolScaleSmall),
    @"medium" : @(UIImageSymbolScaleMedium),
    @"large" : @(UIImageSymbolScaleLarge),
  };
  UIImageSymbolScale scale =
      self.symbolScale == nil ? UIImageSymbolScaleDefault : scales[self.symbolScale].integerValue;
  UIImageSymbolConfiguration *configuration =
      [UIImageSymbolConfiguration configurationWithPointSize:self.size
                                                      weight:self.semibold ? UIImageSymbolWeightSemibold
                                                      : self.light       ? UIImageSymbolWeightLight
                                                                         : UIImageSymbolWeightRegular
                                                       scale:scale];
  if (self.monochrome) {
    configuration = [configuration
        configurationByApplyingConfiguration:[UIImageSymbolConfiguration configurationPreferringMonochrome]];
  }
  self.image = self.name == nil ? nil
      : [UIImage systemImageNamed:self.name withConfiguration:configuration];
}
@end

#endif

#if !TARGET_OS_OSX
// Segmented controls, such as Search's scope, fill the chosen segment with accent/fill (#3A3D44
// Light, #6A6E78 Dark, as packages/mail-core/src/theme.ts sets it) and write its label in
// accent/on-fill, white in both appearances; the other labels take text/primary, black or white at
// 85%. All keep the system font. SwiftUI and Expo UI set no label colour, and Expo UI's fill lands a
// frame after the control appears, so all three are set here once UIKit has launched, before React
// Native renders any control. Delete it once Expo UI sets them.
@interface UnwiredSegmentedControlAppearance : NSObject
@end

@implementation UnwiredSegmentedControlAppearance
+ (void)load
{
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(apply)
                                             name:UIApplicationDidFinishLaunchingNotification
                                           object:nil];
}
+ (void)apply
{
  UISegmentedControl *control = UISegmentedControl.appearance;
  control.selectedSegmentTintColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
    return traits.userInterfaceStyle == UIUserInterfaceStyleDark
               ? [UIColor colorWithRed:0x6A / 255.0 green:0x6E / 255.0 blue:0x78 / 255.0 alpha:1]
               : [UIColor colorWithRed:0x3A / 255.0 green:0x3D / 255.0 blue:0x44 / 255.0 alpha:1];
  }];
  [control setTitleTextAttributes:@{NSForegroundColorAttributeName : UIColor.whiteColor}
                         forState:UIControlStateSelected];
  [control setTitleTextAttributes:@{
    NSForegroundColorAttributeName : [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
      return [UIColor colorWithWhite:traits.userInterfaceStyle == UIUserInterfaceStyleDark ? 1 : 0 alpha:0.85];
    }]
  }
                         forState:UIControlStateNormal];
}
@end

// The bar's title view, sized as React Native lays out its content.
@interface UnwiredBarTitleView : UIView
@property (nonatomic, strong) UIView *content;
@end

static void *UnwiredBarTitleContentBounds = &UnwiredBarTitleContentBounds;

@implementation UnwiredBarTitleView
- (instancetype)initWithFrame:(CGRect)frame
{
  if ((self = [super initWithFrame:frame])) {
    self.translatesAutoresizingMaskIntoConstraints = NO;
  }
  return self;
}
- (void)dealloc { [_content removeObserver:self forKeyPath:@"bounds" context:UnwiredBarTitleContentBounds]; }
- (void)setContent:(UIView *)content
{
  [_content removeObserver:self forKeyPath:@"bounds" context:UnwiredBarTitleContentBounds];
  if (_content.superview == self) [_content removeFromSuperview];
  _content = content;
  if (content != nil) {
    [content addObserver:self forKeyPath:@"bounds" options:0 context:UnwiredBarTitleContentBounds];
    [self addSubview:content];
  }
  [self invalidateIntrinsicContentSize];
}
- (CGSize)intrinsicContentSize { return self.content.bounds.size; }
- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary *)change
                       context:(void *)context
{
  if (context == UnwiredBarTitleContentBounds) {
    [self invalidateIntrinsicContentSize];
  } else {
    [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
  }
}
@end

static UIMenu *UnwiredMenu(NSArray<NSDictionary *> *sections, void (^select)(NSString *identifier));

// Hides the native navigation bar while a compact screen shows its own header. A screen that names
// its Back in backLabel keeps the system bar instead, with backCount beside the chevron, surface
// behind the bar, its React Native child as the bar's title and, given menuSections, More (…)
// beside Back and, given previousLabel and nextLabel, Previous and Next at the trailing end. Given
// doneLabel, the screen is selecting: Select All takes Back's place and Done, filled with accent,
// the trailing end.
@interface UnwiredNavigationChromeView : UIView
@property (nonatomic, weak) UINavigationController *navigation;
@property (nonatomic, weak) UINavigationController *stack;
// The stack's screen holding this view, which a collapsed split view pushes and pops.
@property (nonatomic, weak) UIViewController *screen;
@property (nonatomic, strong) UIViewController *appearance;
@property (nonatomic) BOOL previousHidden;
@property (nonatomic, strong) UnwiredBarTitleView *title;
@property (nonatomic, copy) NSString *backLabel;
@property (nonatomic, copy) NSString *backCount;
@property (nonatomic, strong) UIColor *surface;
@property (nonatomic, copy) NSArray<NSDictionary *> *menuSections;
@property (nonatomic, copy) NSString *menuLabel;
@property (nonatomic, copy) RCTDirectEventBlock onMenuSelect;
@property (nonatomic, copy) NSString *selectAllLabel;
@property (nonatomic, copy) NSString *doneLabel;
@property (nonatomic, strong) UIColor *accent;
@property (nonatomic, copy) RCTDirectEventBlock onSelectAll;
@property (nonatomic, copy) RCTDirectEventBlock onDone;
@property (nonatomic, copy) NSString *previousLabel;
@property (nonatomic, copy) NSString *nextLabel;
@property (nonatomic) BOOL previousEnabled;
@property (nonatomic) BOOL nextEnabled;
@property (nonatomic, copy) RCTDirectEventBlock onStep;
@property (nonatomic, strong) UIBarButtonItem *previousItem;
@property (nonatomic, strong) UIBarButtonItem *nextItem;
// What the bar's items last showed, since the legacy interop sets every prop on each update and a
// new More would close its open menu.
@property (nonatomic, copy) NSArray *itemsKey;
- (void)updateHidden:(BOOL)animated;
@end

// UIKit fills a held Back's history menu from the screens' titles, which these columns leave empty,
// so it showed a blank capsule (#968); Back offers no menu, as react-native-screens'
// disableBackButtonMenu does.
@interface UnwiredBackItem : UIBarButtonItem
@end

@implementation UnwiredBackItem
- (void)setMenu:(UIMenu *)menu {}
@end

// Sets the bar as its screen appears, so UIKit moves it with a push, a pop or an edge swipe,
// and a cancelled swipe restores the covering screen's bar.
@interface UnwiredBarAppearance : UIViewController
@property (nonatomic, weak) UnwiredNavigationChromeView *chrome;
@end

// The count on a disk, as Mail's Back shows unread mail; the template image takes the bar's tint
// and the number shows the glass through it.
static UIImage *UnwiredCountDisk(NSString *count)
{
  NSDictionary *attributes = @{
    NSFontAttributeName : [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightSemibold]
  };
  CGSize text = [count sizeWithAttributes:attributes];
  CGFloat height = 22;
  CGFloat width = MAX(height, ceil(text.width) + 10);
  UIImage *image = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(width, height)]
      imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [UIColor.blackColor setFill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, width, height)
                                    cornerRadius:height / 2] fill];
        CGContextSetBlendMode(context.CGContext, kCGBlendModeClear);
        [count drawAtPoint:CGPointMake((width - text.width) / 2, (height - text.height) / 2)
            withAttributes:attributes];
      }];
  return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

@implementation UnwiredNavigationChromeView
- (void)didMoveToWindow
{
  [super didMoveToWindow];
  if (self.window == nil) return;
  UIResponder *responder = self;
  while (responder != nil && ![responder isKindOfClass:[UIViewController class]]) {
    responder = responder.nextResponder;
  }
  UINavigationController *navigation = ((UIViewController *)responder).navigationController;
  // A collapsed split view nests each column's navigation in one outer stack, which pops them.
  UINavigationController *stack = navigation;
  while (stack.navigationController.splitViewController != nil
         && stack.navigationController.splitViewController == stack.splitViewController) {
    stack = stack.navigationController;
  }
  self.stack = stack;
  UIViewController *screen = (UIViewController *)responder;
  while (screen.parentViewController != nil && screen.parentViewController != stack) {
    screen = screen.parentViewController;
  }
  self.screen = screen;
  if (self.appearance == nil) {
    UnwiredBarAppearance *appearance = [UnwiredBarAppearance new];
    appearance.chrome = self;
    self.appearance = appearance;
  }
  if (responder != nil && self.appearance.parentViewController != responder) {
    [self.appearance willMoveToParentViewController:nil];
    [self.appearance removeFromParentViewController];
    [(UIViewController *)responder addChildViewController:self.appearance];
    [self addSubview:self.appearance.view];
    [self.appearance didMoveToParentViewController:(UIViewController *)responder];
  }
  if (navigation != nil && navigation != self.navigation) {
    self.navigation = navigation;
    self.previousHidden = navigation.navigationBarHidden;
    // Only an uncovered screen sets the shared bar.
    if (stack.topViewController == screen) [self updateHidden:NO];
  }
  [self updateBack];
}

- (void)didMoveToSuperview
{
  [super didMoveToSuperview];
  if (self.superview != nil) return;
  [self.appearance willMoveToParentViewController:nil];
  [self.appearance removeFromParentViewController];
  // A collapsed split view's nested stacks share its outer bar, so only the uncovered screen
  // restores it. Screens leaving the window by a push, a pop or a cancelled swipe keep the bar
  // their appearance set.
  if (self.stack.topViewController == self.screen) {
    [self.navigation setNavigationBarHidden:self.previousHidden animated:NO];
    if (self.navigation.navigationItem.titleView == self.title) {
      self.navigation.navigationItem.titleView = nil;
    }
    if (self.itemsKey != nil) {
      self.navigation.navigationItem.leftBarButtonItems = nil;
      self.navigation.navigationItem.rightBarButtonItems = nil;
      self.navigation.navigationItem.hidesBackButton = NO;
    }
  }
  self.itemsKey = nil;
  self.navigation = nil;
}

- (void)didSetProps:(NSArray<NSString *> *)changedProps
{
  if ([changedProps containsObject:@"backLabel"] && self.stack.topViewController == self.screen) {
    [self updateHidden:NO];
  }
  [self updateBack];
}

// React Native's child is the bar's title view rather than a subview of this zero-sized view.
- (void)didUpdateReactSubviews
{
  UIView *content = self.reactSubviews.firstObject;
  if (content != self.title.content) {
    if (self.title == nil) self.title = [UnwiredBarTitleView new];
    self.title.content = content;
  }
  [self updateBack];
}

// UIKit pops a collapsed split view's screen by the edge swipe only while its bar shows.
- (void)updateHidden:(BOOL)animated
{
  [self.navigation setNavigationBarHidden:self.backLabel == nil || self.stack == self.navigation
                                 animated:animated];
}

// The Back to the screen beneath is that screen's backBarButtonItem.
- (void)updateBack
{
  NSArray<UIViewController *> *screens = self.stack.viewControllers;
  NSUInteger index = [screens indexOfObject:self.navigation];
  if (self.backLabel == nil || self.window == nil || index == NSNotFound || index == 0) return;
  // React Native owns the screen's own background; its column's view lies behind the bar too.
  self.navigation.view.backgroundColor = self.surface;
  self.navigation.navigationItem.titleView = self.title.content == nil ? nil : self.title;
  UIBarButtonItem *back = self.backCount.length == 0
      ? [[UnwiredBackItem alloc] initWithTitle:@"" style:UIBarButtonItemStylePlain target:nil action:nil]
      : [[UnwiredBackItem alloc] initWithImage:UnwiredCountDisk(self.backCount)
                                         style:UIBarButtonItemStylePlain
                                        target:nil
                                        action:nil];
  back.accessibilityLabel = self.backLabel;
  screens[index - 1].navigationItem.backBarButtonItem = back;
  [self updateItems];
}

// More (…) follows Back, as the Inbox's menu frames draw it; while selecting, Select All and Done
// take their places, as the Select Messages frames draw them.
- (void)updateItems
{
  UINavigationItem *item = self.navigation.navigationItem;
  if (item == nil) return;
  NSArray *itemsKey = @[
    [NSValue valueWithNonretainedObject:item], self.menuSections ?: @[], self.menuLabel ?: @"",
    self.selectAllLabel ?: @"", self.doneLabel ?: @"", self.accent ?: NSNull.null,
    self.previousLabel ?: @"", self.nextLabel ?: @""
  ];
  // Moving to another message only enables or disables the steps, so they keep their press.
  self.previousItem.enabled = self.previousEnabled;
  self.nextItem.enabled = self.nextEnabled;
  if ([itemsKey isEqualToArray:self.itemsKey]) return;
  self.itemsKey = itemsKey;
  __weak UnwiredNavigationChromeView *weakSelf = self;
  BOOL selecting = self.doneLabel.length > 0;
  [item setHidesBackButton:selecting animated:YES];
  if (selecting) {
    UIBarButtonItem *all = [[UIBarButtonItem alloc]
        initWithPrimaryAction:[UIAction actionWithTitle:self.selectAllLabel ?: @"" image:nil identifier:nil
                                                handler:^(__kindof UIAction *action) {
                                                  if (weakSelf.onSelectAll) weakSelf.onSelectAll(@{});
                                                }]];
    UIBarButtonItem *done = [[UIBarButtonItem alloc]
        initWithPrimaryAction:[UIAction actionWithTitle:self.doneLabel image:nil identifier:nil
                                                handler:^(__kindof UIAction *action) {
                                                  if (weakSelf.onDone) weakSelf.onDone(@{});
                                                }]];
    done.style = UIBarButtonItemStyleProminent;
    done.tintColor = self.accent;
    item.leftItemsSupplementBackButton = NO;
    item.leftBarButtonItems = self.selectAllLabel.length > 0 ? @[ all ] : nil;
    item.rightBarButtonItems = @[ done ];
    return;
  }
  // The system bar draws adjacent items in one glass capsule, as the Thread frames draw the steps.
  self.previousItem = [self stepItem:NO];
  self.nextItem = [self stepItem:YES];
  item.rightBarButtonItems = self.previousItem == nil || self.nextItem == nil
      ? nil
      : @[ self.nextItem, self.previousItem ];
  if (self.menuSections.count == 0) {
    item.leftBarButtonItems = nil;
    return;
  }
  UIBarButtonItem *more = [[UIBarButtonItem alloc]
      initWithImage:[UIImage systemImageNamed:@"ellipsis"]
               menu:UnwiredMenu(self.menuSections, ^(NSString *identifier) {
                 if (weakSelf.onMenuSelect) weakSelf.onMenuSelect(@{@"id" : identifier});
               })];
  more.accessibilityLabel = self.menuLabel;
  item.leftItemsSupplementBackButton = YES;
  item.leftBarButtonItems = @[ more ];
}

// Previous (chevron.up) or Next (chevron.down) message, with its label for VoiceOver.
- (UIBarButtonItem *)stepItem:(BOOL)next
{
  NSString *label = next ? self.nextLabel : self.previousLabel;
  if (label.length == 0) return nil;
  __weak UnwiredNavigationChromeView *weakSelf = self;
  UIBarButtonItem *step = [[UIBarButtonItem alloc]
      initWithPrimaryAction:[UIAction actionWithTitle:label
                                                image:[UIImage systemImageNamed:next ? @"chevron.down" : @"chevron.up"]
                                           identifier:nil
                                              handler:^(__kindof UIAction *action) {
                                                if (weakSelf.onStep) weakSelf.onStep(@{@"next" : @(next)});
                                              }]];
  step.accessibilityLabel = label;
  step.enabled = next ? self.nextEnabled : self.previousEnabled;
  return step;
}
@end

@implementation UnwiredBarAppearance
- (void)loadView
{
  self.view = [UIView new];
  self.view.userInteractionEnabled = NO;
}

- (void)viewWillAppear:(BOOL)animated
{
  [super viewWillAppear:animated];
  [self.chrome updateHidden:animated];
}
@end

@interface UnwiredNavigationChromeManager : RCTViewManager
@end

@implementation UnwiredNavigationChromeManager
RCT_EXPORT_MODULE(UnwiredNavigationChrome)
RCT_EXPORT_VIEW_PROPERTY(backLabel, NSString)
RCT_EXPORT_VIEW_PROPERTY(backCount, NSString)
RCT_EXPORT_VIEW_PROPERTY(surface, UIColor)
RCT_EXPORT_VIEW_PROPERTY(menuSections, NSArray)
RCT_EXPORT_VIEW_PROPERTY(menuLabel, NSString)
RCT_EXPORT_VIEW_PROPERTY(onMenuSelect, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(selectAllLabel, NSString)
RCT_EXPORT_VIEW_PROPERTY(doneLabel, NSString)
RCT_EXPORT_VIEW_PROPERTY(accent, UIColor)
RCT_EXPORT_VIEW_PROPERTY(onSelectAll, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(onDone, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(previousLabel, NSString)
RCT_EXPORT_VIEW_PROPERTY(nextLabel, NSString)
RCT_EXPORT_VIEW_PROPERTY(previousEnabled, BOOL)
RCT_EXPORT_VIEW_PROPERTY(nextEnabled, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onStep, RCTDirectEventBlock)
- (UIView *)view { return [UnwiredNavigationChromeView new]; }
@end

// The compact Inbox's bottom toolbar: Filter, the system search field and New Message, as Mail
// places them on iPhone. UIKit integrates the screen's search controller into its column's toolbar,
// shows a filtered Inbox's search as a button and gives active search its Close. While messages are
// selected, selectionItems take the toolbar instead, in one glass, as the Select Messages frames
// draw them.
// react-native-screens 4.26.2's split columns offer no header or toolbar options, so this view sets
// them on the column's screen; remove it when Split.Column takes header search and toolbar options.
@interface UnwiredSearchToolbarView : UIView <UISearchControllerDelegate, UISearchResultsUpdating>
// What the toolbar last showed, since the legacy interop sets every prop on each update.
@property (nonatomic, copy) NSArray *itemsKey;
@property (nonatomic) BOOL shownCovered;
@property (nonatomic) BOOL shownSearching;
@property (nonatomic) NSInteger shownFocusRequest;
// A focus request waiting for the field to show, as a reader on iPhone returns to the Inbox.
@property (nonatomic) BOOL focusPending;
@property (nonatomic) NSInteger shownQueryRequest;
// A Saved Search's query waiting for the field to show, as the list returns over Mailboxes.
@property (nonatomic) BOOL queryPending;
// Search opened for a Saved Search, whose keyboard stays down once presenting ends.
@property (nonatomic) BOOL keyboardDown;
// The opened Saved Search's name, which the field shows in its query's place until editing begins.
@property (nonatomic, copy) NSString *savedName;
@property (nonatomic) BOOL resting;
// The Saved Search's query, which an unedited field ends editing with.
@property (nonatomic, copy) NSString *savedQuery;
// The column's navigation, which shows the toolbar and moves it with the column.
@property (nonatomic, weak) UINavigationController *navigation;
@property (nonatomic, weak) UIViewController *screen;
@property (nonatomic, strong) UISearchController *search;
@property (nonatomic, strong) UISwipeGestureRecognizer *swipe;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) NSString *placeholder;
@property (nonatomic, copy) NSString *searchLabel;
@property (nonatomic, copy) NSString *paletteLabel;
@property (nonatomic) BOOL searching;
@property (nonatomic) NSInteger focusRequest;
@property (nonatomic, copy) NSString *query;
@property (nonatomic) NSInteger queryRequest;
@property (nonatomic) BOOL covered;
@property (nonatomic) BOOL ready;
@property (nonatomic) BOOL filtered;
@property (nonatomic, copy) NSString *filterLabel;
@property (nonatomic, copy) NSString *filteredBy;
@property (nonatomic, copy) NSString *filterSummary;
@property (nonatomic, copy) NSString *filterSummaryLabel;
@property (nonatomic, copy) NSString *filterHint;
// Gmail's usage limit paused synchronization: the capsule takes Filter's place.
@property (nonatomic, copy) NSString *pausedCaption;
@property (nonatomic, copy) NSString *pausedDetail;
@property (nonatomic, copy) NSString *pausedLabel;
@property (nonatomic, copy) NSString *pausedHint;
@property (nonatomic, strong) UIColor *pausedTint;
@property (nonatomic, copy) NSString *composeLabel;
@property (nonatomic) BOOL composeEnabled;
@property (nonatomic, strong) UIColor *accent;
@property (nonatomic, strong) UIColor *accentOnFill;
@property (nonatomic, strong) UIColor *accentInk;
@property (nonatomic, copy) RCTDirectEventBlock onSearchFocus;
@property (nonatomic, copy) RCTDirectEventBlock onSearchText;
@property (nonatomic, copy) RCTDirectEventBlock onSearchClose;
@property (nonatomic, copy) RCTDirectEventBlock onPalette;
@property (nonatomic, copy) RCTDirectEventBlock onFilterToggle;
@property (nonatomic, copy) RCTDirectEventBlock onFilterOpen;
@property (nonatomic, copy) RCTDirectEventBlock onPausedOpen;
@property (nonatomic, copy) RCTDirectEventBlock onCompose;
// Each item's `id`, SF Symbol `symbol`, spoken `label`, `enabled` and `destructive`, which draws in
// destructiveTint.
@property (nonatomic, copy) NSArray<NSDictionary *> *selectionItems;
@property (nonatomic, strong) UIColor *destructiveTint;
@property (nonatomic, copy) RCTDirectEventBlock onSelectionItem;
@end

@implementation UnwiredSearchToolbarView
- (instancetype)initWithFrame:(CGRect)frame
{
  if ((self = [super initWithFrame:frame])) {
    _search = [[UISearchController alloc] initWithSearchResultsController:nil];
    _search.delegate = self;
    _search.searchResultsUpdater = self;
    // The Inbox shows the results itself.
    _search.obscuresBackgroundDuringPresentation = NO;
    _search.searchBar.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _search.searchBar.autocorrectionType = UITextAutocorrectionTypeNo;
    _text = @"";
    _composeEnabled = YES;
    [_search.searchBar.searchTextField addTarget:self
                                          action:@selector(fieldBegan)
                                forControlEvents:UIControlEventEditingDidBegin];
    [_search.searchBar.searchTextField addTarget:self
                                          action:@selector(fieldEnded)
                                forControlEvents:UIControlEventEditingDidEnd];
    // Search hides the navigation bar's title, so the field takes its downward swipe to the Command
    // Palette.
    _swipe = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(swipePalette)];
    _swipe.direction = UISwipeGestureRecognizerDirectionDown;
  }
  return self;
}

- (void)swipePalette
{
  if (self.search.active && self.onPalette) self.onPalette(@{});
}

- (void)didMoveToWindow
{
  [super didMoveToWindow];
  if (self.window == nil) return;
  UIResponder *responder = self;
  while (responder != nil && ![responder isKindOfClass:[UIViewController class]]) {
    responder = responder.nextResponder;
  }
  UIViewController *screen = (UIViewController *)responder;
  if (screen != self.screen) {
    [self detach];
    self.screen = screen;
    self.navigation = screen.navigationController;
    screen.navigationItem.searchController = self.search;
    screen.navigationItem.hidesSearchBarWhenScrolling = NO;
    [self updateItems];
    [self updateField];
    [self.navigation setToolbarHidden:self.covered animated:NO];
  }
  [self showQueryWhenShown];
  // The toolbar hosts the field anew on the next turn, after attaching and after a pushed screen
  // returns, dropping its label and actions.
  __weak UnwiredSearchToolbarView *weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    [weakSelf updateField];
  });
  [self focusWhenShown];
}

// Focuses the field on the next turn, once it is in the window and any push or pop has ended: a
// request that leaves iPhone's reader arrives before the Inbox returns.
- (void)focusWhenShown
{
  if (!self.focusPending) return;
  __weak UnwiredSearchToolbarView *weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    UnwiredSearchToolbarView *view = weakSelf;
    if (view == nil || !view.focusPending || view.window == nil) return;
    id<UIViewControllerTransitionCoordinator> transition = view.navigation.transitionCoordinator;
    if (transition != nil) {
      [transition animateAlongsideTransition:nil
                                  completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
                                    [weakSelf focusWhenShown];
                                  }];
      return;
    }
    view.focusPending = NO;
    [view.search.searchBar becomeFirstResponder];
  });
}

// Opens search with the requested query in the field on the next turn, once it is in the window and
// any push or pop has ended, leaving the keyboard down.
- (void)showQueryWhenShown
{
  if (!self.queryPending) return;
  __weak UnwiredSearchToolbarView *weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    UnwiredSearchToolbarView *view = weakSelf;
    if (view == nil || !view.queryPending || view.window == nil) return;
    id<UIViewControllerTransitionCoordinator> transition = view.navigation.transitionCoordinator;
    if (transition != nil) {
      [transition animateAlongsideTransition:nil
                                  completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
                                    [weakSelf showQueryWhenShown];
                                  }];
      return;
    }
    view.queryPending = NO;
    view.search.searchBar.text = view.shownText;
    if (view.search.active) {
      [view.search.searchBar resignFirstResponder];
    } else {
      view.keyboardDown = YES;
      view.search.active = YES;
    }
  });
}

- (void)didMoveToSuperview
{
  [super didMoveToSuperview];
  if (self.superview == nil) [self detach];
}

- (void)detach
{
  self.keyboardDown = NO;
  if (self.screen.navigationItem.searchController == self.search) {
    self.screen.navigationItem.searchController = nil;
  }
  self.screen.toolbarItems = nil;
  [self.navigation setToolbarHidden:YES animated:NO];
  self.screen = nil;
  self.navigation = nil;
}

- (void)updateField
{
  UISearchTextField *field = self.search.searchBar.searchTextField;
  self.search.searchBar.placeholder = self.placeholder;
  field.accessibilityLabel = self.searchLabel;
  __weak UnwiredSearchToolbarView *weakSelf = self;
  field.accessibilityCustomActions = self.paletteLabel == nil ? nil : @[
    [[UIAccessibilityCustomAction alloc] initWithName:self.paletteLabel
                                        actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
                                          if (weakSelf.onPalette) weakSelf.onPalette(@{});
                                          return YES;
                                        }],
  ];
}

- (void)didSetProps:(NSArray<NSString *> *)changedProps
{
  [self updateField];
  // The legacy interop sets every prop on each update, so these act on changed values only.
  NSArray *itemsKey = @[
    @(self.ready), @(self.filtered), self.filterLabel ?: @"", self.filteredBy ?: @"", self.filterSummary ?: @"",
    self.filterSummaryLabel ?: @"", self.filterHint ?: @"", self.composeLabel ?: @"", @(self.composeEnabled),
    self.accent ?: NSNull.null, self.accentOnFill ?: NSNull.null, self.accentInk ?: NSNull.null,
    self.pausedCaption ?: @"", self.pausedDetail ?: @"", self.pausedLabel ?: @"", self.pausedHint ?: @"",
    self.pausedTint ?: NSNull.null, self.selectionItems ?: @[], self.destructiveTint ?: NSNull.null
  ];
  BOOL mounting = self.itemsKey == nil;
  if (![itemsKey isEqualToArray:self.itemsKey]) {
    self.itemsKey = itemsKey;
    [self updateItems];
  }
  if (self.covered != self.shownCovered) {
    self.shownCovered = self.covered;
    [self.navigation setToolbarHidden:self.covered animated:YES];
  }
  if (self.focusRequest != self.shownFocusRequest) {
    self.shownFocusRequest = self.focusRequest;
    // The Command Palette's Search Mail focuses the field, which opens search as a tap on it does.
    if (!mounting) {
      self.focusPending = YES;
      [self focusWhenShown];
    }
  }
  if (self.queryRequest != self.shownQueryRequest) {
    self.shownQueryRequest = self.queryRequest;
    // A Saved Search shows its query as already typed; a toolbar mounting later opens no search.
    if (!mounting) {
      self.text = self.query ?: @"";
      self.savedQuery = self.text;
      self.resting = self.savedName.length > 0;
      self.search.searchBar.text = self.shownText;
      self.queryPending = YES;
      [self showQueryWhenShown];
    }
  }
  // A renamed Saved Search shows its new name; an ended one shows its query.
  if (self.resting && ![self.search.searchBar.text isEqualToString:self.savedName ?: @""]) {
    self.resting = self.savedName.length > 0;
    self.search.searchBar.text = self.shownText;
  }
  if (self.searching == self.shownSearching) return;
  self.shownSearching = self.searching;
  if (!self.searching) {
    // Closing search empties the field, as Close does in the Inbox's own bar.
    self.text = @"";
    self.resting = NO;
    self.search.searchBar.text = @"";
    self.keyboardDown = NO;
    self.search.active = NO;
  }
}

- (void)updateItems
{
  UINavigationItem *item = self.screen.navigationItem;
  if (item == nil) return;
  // Selecting leaves search out, which the selection's items replace.
  UISearchController *search = self.selectionItems.count > 0 ? nil : self.search;
  if (item.searchController != search) item.searchController = search;
  if (self.selectionItems.count > 0) {
    NSMutableArray<UIBarButtonItem *> *items = [NSMutableArray arrayWithObject:[UIBarButtonItem flexibleSpaceItem]];
    __weak UnwiredSearchToolbarView *weakSelf = self;
    for (NSDictionary *selection in self.selectionItems) {
      NSString *identifier = selection[@"id"];
      UIBarButtonItem *button = [[UIBarButtonItem alloc]
          initWithPrimaryAction:[UIAction actionWithTitle:@""
                                                    image:[UIImage systemImageNamed:selection[@"symbol"]]
                                               identifier:nil
                                                  handler:^(__kindof UIAction *action) {
                                                    if (weakSelf.onSelectionItem) weakSelf.onSelectionItem(@{@"id" : identifier});
                                                  }]];
      button.accessibilityLabel = selection[@"label"];
      button.enabled = [selection[@"enabled"] boolValue];
      if ([selection[@"destructive"] boolValue]) button.tintColor = self.destructiveTint;
      [items addObject:button];
    }
    [items addObject:[UIBarButtonItem flexibleSpaceItem]];
    self.screen.toolbarItems = items;
    return;
  }
  BOOL paused = self.pausedCaption.length > 0;
  // A filtered or paused Inbox gives its toolbar to the filter or the capsule, so search waits
  // behind its button.
  item.preferredSearchBarPlacement = self.filtered || paused ? UINavigationItemSearchBarPlacementIntegratedButton
                                                             : UINavigationItemSearchBarPlacementIntegrated;
  NSMutableArray<UIBarButtonItem *> *items = [NSMutableArray array];
  if (self.ready && paused) {
    [items addObject:[self pausedItem]];
    [items addObject:[UIBarButtonItem flexibleSpaceItem]];
    [items addObject:[UIBarButtonItem fixedSpaceItemOfWidth:0]];
  } else if (self.ready) {
    // On, the filter fills its circle and shares one glass with the summary, as the frames draw.
    UIImage *image = self.filtered
                         ? [UIImage systemImageNamed:@"line.3.horizontal.decrease.circle.fill"
                                   withConfiguration:[[UIImageSymbolConfiguration configurationWithPointSize:34]
                                                         configurationByApplyingConfiguration:
                                                             [UIImageSymbolConfiguration
                                                                 configurationWithPaletteColors:@[
                                                                   self.accentOnFill ?: UIColor.whiteColor,
                                                                   self.accent ?: UIColor.labelColor
                                                                 ]]]]
                         : [UIImage systemImageNamed:@"line.3.horizontal.decrease"];
    UIBarButtonItem *filter = [[UIBarButtonItem alloc] initWithImage:image
                                                                style:UIBarButtonItemStylePlain
                                                               target:self
                                                               action:@selector(toggleFilter)];
    filter.accessibilityLabel = self.filterLabel;
    // A toggle, as UIKit marks its own: selected while on.
    filter.accessibilityTraits = UIAccessibilityTraitButton | UIAccessibilityTraitToggleButton |
                                 (self.filtered ? UIAccessibilityTraitSelected : 0);
    [items addObject:filter];
    if (self.filtered) {
      [items addObject:[self summaryItem]];
      [items addObject:[UIBarButtonItem flexibleSpaceItem]];
    }
    // Fixed spaces part the filter, search and New Message into the separate glass the frames draw.
    [items addObject:[UIBarButtonItem fixedSpaceItemOfWidth:0]];
  }
  [items addObject:item.searchBarPlacementBarButtonItem];
  [items addObject:[UIBarButtonItem fixedSpaceItemOfWidth:0]];
  UIBarButtonItem *compose = [[UIBarButtonItem alloc]
      initWithImage:[UIImage systemImageNamed:@"square.and.pencil"]
              style:UIBarButtonItemStylePlain
             target:self
             action:@selector(compose)];
  compose.accessibilityLabel = self.composeLabel;
  compose.enabled = self.composeEnabled;
  [items addObject:compose];
  self.screen.toolbarItems = items;
}

// What the Inbox is filtered by, which opens Filters.
- (UIBarButtonItem *)summaryItem
{
  UIButtonConfiguration *configuration = [UIButtonConfiguration plainButtonConfiguration];
  // Caption 1 on two lines: the caption semibold in the label colour, the value in accent ink. One
  // title keeps the value out of the accessibility value, which the label already names.
  UIFontMetrics *caption = [UIFontMetrics metricsForTextStyle:UIFontTextStyleCaption1];
  NSMutableAttributedString *title = [[NSMutableAttributedString alloc]
      initWithString:[NSString stringWithFormat:@"%@\n", self.filteredBy ?: @""]
          attributes:@{
            NSFontAttributeName : [caption scaledFontForFont:[UIFont systemFontOfSize:12 weight:UIFontWeightSemibold]],
            NSForegroundColorAttributeName : UIColor.labelColor,
          }];
  [title appendAttributedString:[[NSAttributedString alloc]
                                    initWithString:self.filterSummary ?: @""
                                        attributes:@{
                                          NSFontAttributeName : [caption scaledFontForFont:[UIFont systemFontOfSize:12]],
                                          NSForegroundColorAttributeName : self.accentInk ?: UIColor.labelColor,
                                        }]];
  configuration.attributedTitle = title;
  configuration.image = [UIImage systemImageNamed:@"chevron.down"
                                withConfiguration:[UIImageSymbolConfiguration
                                                      configurationWithPointSize:10
                                                                          weight:UIImageSymbolWeightSemibold]];
  configuration.imagePlacement = NSDirectionalRectEdgeTrailing;
  configuration.imagePadding = 4;
  configuration.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
  // The summary starts beside the filter's circle, as the frames draw.
  NSDirectionalEdgeInsets insets = configuration.contentInsets;
  insets.leading = 0;
  configuration.contentInsets = insets;
  configuration.baseForegroundColor = self.accentInk;
  __weak UnwiredSearchToolbarView *weakSelf = self;
  UIButton *button = [UIButton buttonWithConfiguration:configuration
                                         primaryAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
                                           if (weakSelf.onFilterOpen) weakSelf.onFilterOpen(@{});
                                         }]];
  button.accessibilityLabel = self.filterSummaryLabel;
  button.accessibilityHint = self.filterHint;
  return [[UIBarButtonItem alloc] initWithCustomView:button];
}

// The Sync Status Capsule while Gmail's usage limit pauses synchronization, which opens Sync Status:
// a clock, then the caption and Gmail's time, as the "Capsule · Gmail paused" frame draws.
- (UIBarButtonItem *)pausedItem
{
  UIButtonConfiguration *configuration = [UIButtonConfiguration plainButtonConfiguration];
  UIFontMetrics *caption = [UIFontMetrics metricsForTextStyle:UIFontTextStyleCaption1];
  NSMutableAttributedString *title = [[NSMutableAttributedString alloc]
      initWithString:self.pausedCaption
          attributes:@{
            NSFontAttributeName : [caption scaledFontForFont:[UIFont systemFontOfSize:12 weight:UIFontWeightSemibold]],
            NSForegroundColorAttributeName : UIColor.labelColor,
          }];
  if (self.pausedDetail.length > 0) {
    [title appendAttributedString:[[NSAttributedString alloc]
                                      initWithString:[NSString stringWithFormat:@"\n%@", self.pausedDetail]
                                          attributes:@{
                                            NSFontAttributeName : [caption scaledFontForFont:[UIFont systemFontOfSize:12]],
                                            NSForegroundColorAttributeName : self.accentInk ?: UIColor.labelColor,
                                          }]];
  }
  configuration.attributedTitle = title;
  // The clock keeps the warning colour; the title keeps its own colours.
  configuration.image = [[UIImage systemImageNamed:@"clock"
                                 withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:20]]
      imageWithTintColor:self.pausedTint ?: UIColor.systemOrangeColor
           renderingMode:UIImageRenderingModeAlwaysOriginal];
  configuration.imagePadding = 8;
  configuration.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
  __weak UnwiredSearchToolbarView *weakSelf = self;
  UIButton *button = [UIButton buttonWithConfiguration:configuration
                                         primaryAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
                                           if (weakSelf.onPausedOpen) weakSelf.onPausedOpen(@{});
                                         }]];
  button.accessibilityLabel = self.pausedLabel;
  button.accessibilityHint = self.pausedHint;
  return [[UIBarButtonItem alloc] initWithCustomView:button];
}

- (NSString *)shownText
{
  return self.resting ? self.savedName : self.text;
}

// Editing a Saved Search starts from its query, which focusing alone leaves its own.
- (void)fieldBegan
{
  if (self.keyboardDown || !self.resting) return;
  self.resting = NO;
  self.search.searchBar.text = self.text;
}

- (void)fieldEnded
{
  if (self.resting || self.savedName.length == 0 || !self.search.active) return;
  if (![self.search.searchBar.text isEqualToString:self.savedQuery]) return;
  self.resting = YES;
  self.search.searchBar.text = self.savedName;
}

- (void)toggleFilter
{
  if (self.onFilterToggle) self.onFilterToggle(@{});
}

- (void)compose
{
  if (self.onCompose) self.onCompose(@{});
}

- (void)willPresentSearchController:(UISearchController *)searchController
{
  if (self.onSearchFocus) self.onSearchFocus(@{});
}

- (void)didPresentSearchController:(UISearchController *)searchController
{
  // The toolbar hosts the field anew when search opens, dropping recognizers added before.
  UITextField *field = searchController.searchBar.searchTextField;
  if (![field.gestureRecognizers containsObject:self.swipe]) [field addGestureRecognizer:self.swipe];
  if (self.keyboardDown) {
    self.keyboardDown = NO;
    [field resignFirstResponder];
  }
}

- (void)didDismissSearchController:(UISearchController *)searchController
{
  // A presentation that ends before it completes keeps no lowered keyboard for the next search.
  self.keyboardDown = NO;
  if (self.searching && self.onSearchClose) self.onSearchClose(@{});
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController
{
  NSString *text = searchController.searchBar.text ?: @"";
  if (self.resting) {
    if ([text isEqualToString:self.savedName]) return;
    // Clearing the name edits the query.
    self.resting = NO;
  }
  if ([text isEqualToString:self.text]) return;
  self.text = text;
  if (self.onSearchText) self.onSearchText(@{@"text" : text});
}
@end

@interface UnwiredSearchToolbarManager : RCTViewManager
@end

@implementation UnwiredSearchToolbarManager
RCT_EXPORT_MODULE(UnwiredSearchToolbar)
RCT_EXPORT_VIEW_PROPERTY(placeholder, NSString)
RCT_EXPORT_VIEW_PROPERTY(searchLabel, NSString)
RCT_EXPORT_VIEW_PROPERTY(paletteLabel, NSString)
RCT_EXPORT_VIEW_PROPERTY(searching, BOOL)
RCT_EXPORT_VIEW_PROPERTY(focusRequest, NSInteger)
RCT_EXPORT_VIEW_PROPERTY(query, NSString)
RCT_EXPORT_VIEW_PROPERTY(queryRequest, NSInteger)
RCT_EXPORT_VIEW_PROPERTY(savedName, NSString)
RCT_EXPORT_VIEW_PROPERTY(covered, BOOL)
RCT_EXPORT_VIEW_PROPERTY(ready, BOOL)
RCT_EXPORT_VIEW_PROPERTY(filtered, BOOL)
RCT_EXPORT_VIEW_PROPERTY(filterLabel, NSString)
RCT_EXPORT_VIEW_PROPERTY(filteredBy, NSString)
RCT_EXPORT_VIEW_PROPERTY(filterSummary, NSString)
RCT_EXPORT_VIEW_PROPERTY(filterSummaryLabel, NSString)
RCT_EXPORT_VIEW_PROPERTY(filterHint, NSString)
RCT_EXPORT_VIEW_PROPERTY(pausedCaption, NSString)
RCT_EXPORT_VIEW_PROPERTY(pausedDetail, NSString)
RCT_EXPORT_VIEW_PROPERTY(pausedLabel, NSString)
RCT_EXPORT_VIEW_PROPERTY(pausedHint, NSString)
RCT_EXPORT_VIEW_PROPERTY(pausedTint, UIColor)
RCT_EXPORT_VIEW_PROPERTY(composeLabel, NSString)
RCT_EXPORT_VIEW_PROPERTY(composeEnabled, BOOL)
RCT_EXPORT_VIEW_PROPERTY(accent, UIColor)
RCT_EXPORT_VIEW_PROPERTY(accentOnFill, UIColor)
RCT_EXPORT_VIEW_PROPERTY(accentInk, UIColor)
RCT_EXPORT_VIEW_PROPERTY(onSearchFocus, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(onSearchText, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(onSearchClose, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(onPalette, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(onFilterToggle, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(onFilterOpen, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(onPausedOpen, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(onCompose, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(selectionItems, NSArray)
RCT_EXPORT_VIEW_PROPERTY(destructiveTint, UIColor)
RCT_EXPORT_VIEW_PROPERTY(onSelectionItem, RCTDirectEventBlock)
- (UIView *)view { return [UnwiredSearchToolbarView new]; }
@end
#endif

// The system context menu for its content: long-press or pointer secondary click on iPhone and
// iPad, right-click or Control-click on the Mac. Sections are separated groups of items, each an
// `id`, `title` and SF Symbol `symbol`, optionally `destructive` or a submenu of `items`; a
// `palette` section shows its items side by side on iPhone and iPad.
@interface UnwiredContextMenuView : RCTView
@property (nonatomic, copy) NSArray<NSDictionary *> *sections;
@property (nonatomic, copy) RCTDirectEventBlock onSelect;
#if TARGET_OS_OSX
@property (nonatomic, strong) NSColor *destructiveColor;
// Reports `open` as the menu opens and closes, so the content can show it is the menu's target.
@property (nonatomic, copy) RCTDirectEventBlock onOpen;
#else
@property (nonatomic, strong) UIColor *previewColor;
@property (nonatomic) CGFloat previewRadius;
// A title over the menu, such as the pressed attachment's file name.
@property (nonatomic, copy) NSString *menuTitle;
// Reports `previewing` as the menu shows and ends, so the content can take the lifted card's
// layout: the preview draws the view live.
@property (nonatomic, copy) RCTDirectEventBlock onPreview;
#endif
@end

#if TARGET_OS_OSX
// A bridged color, or nil.
static NSColor *UnwiredColor(id value)
{
  return UnwiredBridgeColorIsReadable(value) ? [RCTConvert NSColor:value] : nil;
}

static NSMenu *UnwiredMenuOf(NSString *title, NSArray<NSDictionary *> *sections, id target, NSColor *destructiveColor);

// A Mail Profile's 20pt monogram: its `symbol`, or with none its `letter`, in white on a circle of
// its hex `color`.
static NSImage *UnwiredMonogram(NSDictionary *monogram)
{
  unsigned int rgb = UnwiredBridgeRGB(monogram[@"color"]);
  NSColor *fill = [NSColor colorWithSRGBRed:((rgb >> 16) & 0xFF) / 255.0
                                      green:((rgb >> 8) & 0xFF) / 255.0
                                       blue:(rgb & 0xFF) / 255.0
                                      alpha:1];
  NSString *symbol = UnwiredBridgeText(monogram[@"symbol"]);
  NSImage *glyph = symbol.length == 0 ? nil : [[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil]
      imageWithSymbolConfiguration:[[NSImageSymbolConfiguration configurationWithPointSize:8 weight:NSFontWeightRegular]
          configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[NSColor.whiteColor]]]];
  NSAttributedString *letter = [[NSAttributedString alloc] initWithString:UnwiredBridgeText(monogram[@"letter"])
      attributes:@{NSFontAttributeName: [NSFont systemFontOfSize:9 weight:NSFontWeightSemibold],
                   NSForegroundColorAttributeName: NSColor.whiteColor}];
  return [NSImage imageWithSize:NSMakeSize(20, 20) flipped:NO drawingHandler:^BOOL(NSRect rect) {
    [fill setFill];
    [[NSBezierPath bezierPathWithOvalInRect:rect] fill];
    NSSize size = glyph != nil ? glyph.size : letter.size;
    NSRect centered = NSMakeRect(NSMidX(rect) - size.width / 2, NSMidY(rect) - size.height / 2, size.width, size.height);
    if (glyph != nil) {
      [glyph drawInRect:centered];
    } else {
      [letter drawInRect:centered];
    }
    return YES;
  }];
}

// An item sends `select:` to `target` with its `id`; `symbol`, its `symbolColor`, a `monogram` in
// its place, `checked` and `disabled` are optional. A `header` is the menu's nonselectable section
// header. An item without a string `id` selects nothing.
static NSMenuItem *UnwiredMenuItem(NSDictionary *item, id target, NSColor *destructiveColor)
{
  NSString *title = UnwiredBridgeText(item[@"title"]);
  if ([item[@"header"] boolValue]) return [NSMenuItem sectionHeaderWithTitle:title];
  NSMenuItem *menuItem = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
  NSString *accessibilityLabel = UnwiredBridgeText(item[@"accessibilityLabel"]);
  if (accessibilityLabel.length > 0) menuItem.accessibilityLabel = accessibilityLabel;
  NSString *symbol = UnwiredBridgeText(item[@"symbol"]);
  NSImage *image = symbol.length == 0 ? nil : [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
  if ([item[@"monogram"] isKindOfClass:NSDictionary.class]) image = UnwiredMonogram(item[@"monogram"]);
  NSColor *symbolColor = UnwiredColor(item[@"symbolColor"]);
  if (symbolColor != nil) {
    image = [image imageWithSymbolConfiguration:
        [NSImageSymbolConfiguration configurationWithPaletteColors:@[symbolColor]]];
  }
  if ([item[@"destructive"] boolValue]) {
    menuItem.attributedTitle = [[NSAttributedString alloc] initWithString:title
        attributes:@{NSForegroundColorAttributeName: destructiveColor ?: NSColor.systemRedColor}];
    image = [image imageWithSymbolConfiguration:
        [NSImageSymbolConfiguration configurationWithHierarchicalColor:destructiveColor]];
  }
  menuItem.image = image;
  // macOS 27 hides menu images by default; the design shows them.
  menuItem.preferredImageVisibility = NSMenuItemImageVisibilityVisible;
  NSString *subtitle = UnwiredBridgeText(item[@"subtitle"]);
  if (subtitle.length > 0) menuItem.subtitle = subtitle;
  menuItem.state = [item[@"checked"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
  menuItem.enabled = ![item[@"disabled"] boolValue];
  // A `shortcut` shows the key the app answers, `key` (`delete` for ⌫) with `shift` optional, in
  // AppKit's shortcut column.
  NSDictionary *shortcut = [item[@"shortcut"] isKindOfClass:NSDictionary.class] ? item[@"shortcut"] : nil;
  NSString *key = UnwiredBridgeText(shortcut[@"key"]);
  if (key.length > 0) {
    menuItem.keyEquivalent = [key isEqualToString:@"delete"] ? @"\b" : key;
    menuItem.keyEquivalentModifierMask = [shortcut[@"shift"] boolValue] ? NSEventModifierFlagShift : 0;
  }
  NSArray<NSDictionary *> *items = item[@"items"];
  NSArray<NSDictionary *> *sections = item[@"sections"];
  if (items != nil || sections != nil) {
    menuItem.submenu = UnwiredMenuOf(title, sections ?: @[@{@"items": items}], target, destructiveColor);
  } else if (UnwiredBridgeText(item[@"id"]).length > 0) {
    menuItem.target = target;
    menuItem.action = @selector(select:);
    menuItem.representedObject = item[@"id"];
  }
  return menuItem;
}

// Sections of items, set apart by separators.
static NSMenu *UnwiredMenuOf(NSString *title, NSArray<NSDictionary *> *sections, id target, NSColor *destructiveColor)
{
  NSMenu *menu = [[NSMenu alloc] initWithTitle:title];
  menu.autoenablesItems = NO;
  // A `detail` trails its title on the same line, right-aligned at the widest item's edge; a
  // disabled note wider than that wraps to it in small type.
  NSFont *font = [NSFont menuFontOfSize:0];
  NSFont *small = [NSFont menuFontOfSize:NSFont.smallSystemFontSize];
  NSDictionary *measure = @{NSFontAttributeName: font};
  CGFloat column = 0;
  BOOL details = NO;
  for (NSDictionary *section in sections) {
    for (NSDictionary *item in section[@"items"]) {
      NSString *detail = UnwiredBridgeText(item[@"detail"]);
      if ([item[@"disabled"] boolValue] && detail.length == 0) continue;
      CGFloat width = [UnwiredBridgeText(item[@"title"]) sizeWithAttributes:measure].width;
      if (detail.length > 0) {
        details = YES;
        width += 24 + [detail sizeWithAttributes:measure].width;
      }
      column = MAX(column, width);
    }
  }
  NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
  paragraph.tabStops = @[[[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentRight location:column options:@{}]];
  for (NSDictionary *section in sections) {
    if (menu.numberOfItems > 0) [menu addItem:[NSMenuItem separatorItem]];
    for (NSDictionary *item in section[@"items"]) {
      NSMenuItem *menuItem = UnwiredMenuItem(item, target, destructiveColor);
      NSString *title = UnwiredBridgeText(item[@"title"]);
      NSString *detail = UnwiredBridgeText(item[@"detail"]);
      NSString *accessibilityLabel = UnwiredBridgeText(item[@"accessibilityLabel"]);
      if (detail.length > 0) {
        NSMutableAttributedString *line = [[NSMutableAttributedString alloc]
            initWithString:[title stringByAppendingString:@"\t"]
                attributes:@{NSFontAttributeName: font, NSParagraphStyleAttributeName: paragraph}];
        [line appendAttributedString:[[NSAttributedString alloc] initWithString:detail
            attributes:@{NSFontAttributeName: font, NSParagraphStyleAttributeName: paragraph,
                         NSForegroundColorAttributeName: NSColor.secondaryLabelColor}]];
        menuItem.attributedTitle = line;
        if (accessibilityLabel.length == 0) {
          menuItem.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", title, detail];
        }
      } else if (details && [item[@"disabled"] boolValue]
                 && [title sizeWithAttributes:measure].width > column) {
        NSMutableString *note = [NSMutableString string];
        NSString *line = @"";
        for (NSString *word in [title componentsSeparatedByString:@" "]) {
          NSString *longer = line.length == 0 ? word : [line stringByAppendingFormat:@" %@", word];
          if (line.length > 0 && [longer sizeWithAttributes:@{NSFontAttributeName: small}].width > column) {
            [note appendFormat:@"%@\n", line];
            line = word;
          } else {
            line = longer;
          }
        }
        [note appendString:line];
        menuItem.attributedTitle = [[NSAttributedString alloc] initWithString:note
            attributes:@{NSFontAttributeName: small, NSForegroundColorAttributeName: NSColor.secondaryLabelColor}];
        menuItem.accessibilityLabel = accessibilityLabel.length > 0 ? accessibilityLabel : title;
      }
      [menu addItem:menuItem];
    }
  }
  return menu;
}

@implementation UnwiredContextMenuView
- (NSMenu *)menuForEvent:(NSEvent *)event
{
  if (self.sections.count == 0) return [super menuForEvent:event];
  return UnwiredMenuOf(@"", self.sections, self, self.destructiveColor);
}

- (void)willOpenMenu:(NSMenu *)menu withEvent:(NSEvent *)event
{
  [super willOpenMenu:menu withEvent:event];
  if (self.onOpen) self.onOpen(@{@"open": @YES});
}

- (void)didCloseMenu:(NSMenu *)menu withEvent:(NSEvent *)event
{
  [super didCloseMenu:menu withEvent:event];
  if (self.onOpen) self.onOpen(@{@"open": @NO});
}

- (void)select:(NSMenuItem *)sender
{
  if (self.onSelect) self.onSelect(@{@"id": sender.representedObject});
}
@end
#else
static UIMenu *UnwiredMenu(NSArray<NSDictionary *> *sections, void (^select)(NSString *identifier));

// A `#RRGGBB` color.
static UIColor *UnwiredHexColor(id hex)
{
  unsigned int rgb = UnwiredBridgeRGB(hex);
  return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0 green:((rgb >> 8) & 0xFF) / 255.0
                          blue:(rgb & 0xFF) / 255.0 alpha:1];
}

// A Mail Profile's monogram as a menu item image, 28pt on iPhone and 24pt on iPad: its `symbol`, or
// with none its `letter`, in white on a circle of its hex `color`. The glyph scales with the circle.
static UIImage *UnwiredMonogram(NSDictionary *monogram)
{
  CGFloat size = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad ? 24 : 28;
  NSString *symbol = UnwiredBridgeText(monogram[@"symbol"]);
  UIImage *glyph = symbol.length == 0 ? nil : [[UIImage systemImageNamed:symbol
      withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:ceil(size * 0.4)
                                                                         weight:UIImageSymbolWeightRegular]]
      imageWithTintColor:UIColor.whiteColor renderingMode:UIImageRenderingModeAlwaysOriginal];
  NSAttributedString *letter = [[NSAttributedString alloc] initWithString:UnwiredBridgeText(monogram[@"letter"])
      attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:ceil(size * 0.45) weight:UIFontWeightSemibold],
                   NSForegroundColorAttributeName: UIColor.whiteColor}];
  CGSize content = glyph != nil ? glyph.size : letter.size;
  CGRect centered = CGRectMake((size - content.width) / 2, (size - content.height) / 2, content.width, content.height);
  UIImage *image = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(size, size)]
      imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
        [UnwiredHexColor(monogram[@"color"]) setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, size, size)] fill];
        if (glyph != nil) {
          [glyph drawInRect:centered];
        } else {
          [letter drawInRect:centered];
        }
      }];
  return [image imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

// An item without a string `id` selects nothing.
static UIMenuElement *UnwiredMenuElement(NSDictionary *item, void (^select)(NSString *identifier))
{
  NSString *title = UnwiredBridgeText(item[@"title"]);
  NSString *symbol = UnwiredBridgeText(item[@"symbol"]);
  UIImage *image = symbol.length > 0 ? [UIImage systemImageNamed:symbol] : nil;
  // A colored symbol, such as a swatch, keeps its color instead of the menu's tint.
  NSString *symbolColor = UnwiredBridgeText(item[@"symbolColor"]);
  if (image != nil && symbolColor.length == 7) {
    image = [image imageWithTintColor:UnwiredHexColor(symbolColor) renderingMode:UIImageRenderingModeAlwaysOriginal];
  }
  if ([item[@"monogram"] isKindOfClass:NSDictionary.class]) image = UnwiredMonogram(item[@"monogram"]);
  NSArray<NSDictionary *> *sections = item[@"sections"];
  if (sections != nil) {
    return [UIMenu menuWithTitle:title image:image identifier:nil options:0
                        children:UnwiredMenu(sections, select).children];
  }
  NSArray<NSDictionary *> *items = item[@"items"];
  if (items != nil) {
    NSMutableArray<UIMenuElement *> *children = [NSMutableArray new];
    for (NSDictionary *child in items) [children addObject:UnwiredMenuElement(child, select)];
    return [UIMenu menuWithTitle:title image:image identifier:nil options:0 children:children];
  }
  NSString *identifier = UnwiredBridgeText(item[@"id"]);
  UIAction *action = [UIAction actionWithTitle:title image:image identifier:nil
      handler:^(__unused UIAction *action) {
        if (identifier.length > 0) select(identifier);
      }];
  if ([item[@"destructive"] boolValue]) action.attributes |= UIMenuElementAttributesDestructive;
  if ([item[@"disabled"] boolValue]) action.attributes |= UIMenuElementAttributesDisabled;
  NSString *subtitle = UnwiredBridgeText(item[@"subtitle"]);
  if (subtitle.length > 0) action.subtitle = subtitle;
  NSString *accessibilityLabel = UnwiredBridgeText(item[@"accessibilityLabel"]);
  if (accessibilityLabel.length > 0) action.accessibilityLabel = accessibilityLabel;
  if ([item[@"checked"] boolValue]) action.state = UIMenuElementStateOn;
  return action;
}

static UIMenu *UnwiredMenu(NSArray<NSDictionary *> *sections, void (^select)(NSString *identifier))
{
  NSMutableArray<UIMenuElement *> *groups = [NSMutableArray new];
  for (NSDictionary *section in sections) {
    NSMutableArray<UIMenuElement *> *elements = [NSMutableArray new];
    for (NSDictionary *item in section[@"items"]) [elements addObject:UnwiredMenuElement(item, select)];
    UIMenu *group = [UIMenu menuWithTitle:UnwiredBridgeText(section[@"title"]) image:nil identifier:nil
                                  options:UIMenuOptionsDisplayInline children:elements];
    if ([section[@"palette"] boolValue]) group.preferredElementSize = UIMenuElementSizeMedium;
    [groups addObject:group];
  }
  return [UIMenu menuWithChildren:groups];
}

@interface UnwiredContextMenuView () <UIContextMenuInteractionDelegate>
@end

@implementation UnwiredContextMenuView
- (instancetype)initWithFrame:(CGRect)frame
{
  if ((self = [super initWithFrame:frame])) {
    [self addInteraction:[[UIContextMenuInteraction alloc] initWithDelegate:self]];
  }
  return self;
}

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                        configurationForMenuAtLocation:(CGPoint)location
{
  if (self.sections.count == 0) return nil;
  __weak UnwiredContextMenuView *weakSelf = self;
  return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil
      actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
        UIMenu *menu = UnwiredMenu(weakSelf.sections, ^(NSString *identifier) {
          if (weakSelf.onSelect) weakSelf.onSelect(@{@"id": identifier});
        });
        return weakSelf.menuTitle.length == 0
                   ? menu
                   : [UIMenu menuWithTitle:weakSelf.menuTitle children:menu.children];
      }];
}

// The pressed content lifts as an opaque card, as transparent rows and headers would not read.
// A choice can redraw or remove the content before the menu finishes closing; a preview needs
// a view in a window, so the menu then closes without one (#3620).
- (UITargetedPreview *)preview
{
  if (!self.window) return nil;
  UIPreviewParameters *parameters = [UIPreviewParameters new];
  parameters.backgroundColor = self.previewColor;
  parameters.visiblePath = [UIBezierPath bezierPathWithRoundedRect:self.bounds cornerRadius:self.previewRadius];
  return [[UITargetedPreview alloc] initWithView:self parameters:parameters];
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction
    willDisplayMenuForConfiguration:(UIContextMenuConfiguration *)configuration
                           animator:(id<UIContextMenuInteractionAnimating>)animator
{
  if (self.onPreview) self.onPreview(@{@"previewing": @YES});
}

// The content returns to its own layout as the card settles back into place.
- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction
       willEndForConfiguration:(UIContextMenuConfiguration *)configuration
                      animator:(id<UIContextMenuInteractionAnimating>)animator
{
  if (self.onPreview) self.onPreview(@{@"previewing": @NO});
}

- (UITargetedPreview *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                                configuration:(UIContextMenuConfiguration *)configuration
        highlightPreviewForItemWithIdentifier:(id<NSCopying>)identifier
{
  return [self preview];
}

- (UITargetedPreview *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                                configuration:(UIContextMenuConfiguration *)configuration
          dismissalPreviewForItemWithIdentifier:(id<NSCopying>)identifier
{
  return [self preview];
}
@end
#endif

@interface UnwiredContextMenuManager : RCTViewManager
@end

@implementation UnwiredContextMenuManager
RCT_EXPORT_MODULE(UnwiredContextMenu)
RCT_EXPORT_VIEW_PROPERTY(sections, NSArray)
RCT_EXPORT_VIEW_PROPERTY(onSelect, RCTDirectEventBlock)
#if TARGET_OS_OSX
RCT_EXPORT_VIEW_PROPERTY(destructiveColor, NSColor)
RCT_EXPORT_VIEW_PROPERTY(onOpen, RCTDirectEventBlock)
#else
RCT_EXPORT_VIEW_PROPERTY(previewColor, UIColor)
RCT_EXPORT_VIEW_PROPERTY(previewRadius, CGFloat)
RCT_EXPORT_VIEW_PROPERTY(menuTitle, NSString)
RCT_EXPORT_VIEW_PROPERTY(onPreview, RCTDirectEventBlock)
#endif
- (UnwiredPlatformView *)view { return [UnwiredContextMenuView new]; }
@end

#if TARGET_OS_OSX
// Answers one pop-up menu with its chosen item's id, or null when nothing was chosen.
@interface UnwiredMenuChoice : NSObject
@property (nonatomic, copy) RCTPromiseResolveBlock resolve;
@end

@implementation UnwiredMenuChoice
- (void)select:(NSMenuItem *)sender { [self answer:sender.representedObject]; }

- (void)answer:(id)value
{
  if (self.resolve) self.resolve(value);
  self.resolve = nil;
}
@end

// A control's menu, dropping below it with any checked item marked. React Native
// macOS's ActionSheetIOS menu has no checked or destructive items and no separators.
@interface UnwiredMenu : NSObject <RCTBridgeModule>
@end

@implementation UnwiredMenu
@synthesize viewRegistry_DEPRECATED = _viewRegistry_DEPRECATED;
RCT_EXPORT_MODULE()

- (dispatch_queue_t)methodQueue { return dispatch_get_main_queue(); }

RCT_EXPORT_METHOD(show:(nonnull NSNumber *)anchor
                  sections:(NSArray<NSDictionary *> *)sections
                  destructiveColor:(id)destructiveColor
                  resolve:(RCTPromiseResolveBlock)resolve
                  reject:(RCTPromiseRejectBlock)reject)
{
  NSView *view = [self.viewRegistry_DEPRECATED viewForReactTag:anchor];
  UnwiredMenuChoice *choice = [UnwiredMenuChoice new];
  choice.resolve = resolve;
  NSMenu *menu = UnwiredMenuOf(@"", sections, choice, UnwiredColor(destructiveColor));
  NSRect bounds = view.bounds;
  // The menu drops below its control, as the design's Mac menus do.
  CGFloat bottom = view.isFlipped ? NSMaxY(bounds) : NSMinY(bounds);
  // Tracking returns once the menu closes, after sending a chosen item's action.
  if (view.window != nil && menu.numberOfItems > 0) {
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMinX(bounds), bottom) inView:view];
  }
  [choice answer:[NSNull null]];
}
@end

// A pop-up or pull-down button that AppKit draws, focuses and opens, showing `text` and an optional
// symbol in either mode, with its items in sections set apart by separators. The button sits inside
// a plain view, so that React Native's wrapper stays out of accessibility and VoiceOver reaches
// only the button.
// React Native macOS 0.83.0 has no pop-up button; remove this view when it offers one.
@interface UnwiredPopUpButtonView : NSView
@property (nonatomic, copy) NSArray<NSDictionary *> *sections;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) NSString *symbol;
@property (nonatomic) BOOL pullsDown;
// A reader toolbar's pull-down: only its symbol, like the toolbar's buttons, with no bezel or arrow.
@property (nonatomic) BOOL toolbar;
// A Settings row's trailing value: its title and chevrons on the row, with no bezel.
@property (nonatomic) BOOL borderless;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSColor *destructiveColor;
@property (nonatomic) BOOL enabled;
@property (nonatomic, copy) RCTDirectEventBlock onSelect;
@end

@implementation UnwiredPopUpButtonView {
  NSPopUpButton *_button;
}
- (instancetype)initWithFrame:(NSRect)frame
{
  if ((self = [super initWithFrame:frame])) {
    _enabled = YES;
    _button = [[NSPopUpButton alloc] initWithFrame:self.bounds pullsDown:NO];
    _button.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _button.autoenablesItems = NO;
    [self addSubview:_button];
  }
  return self;
}
- (BOOL)isAccessibilityElement { return NO; }
- (void)setLabel:(NSString *)label { _label = [label copy]; _button.accessibilityLabel = label; }
- (void)setEnabled:(BOOL)enabled { _enabled = enabled; _button.enabled = enabled; }
// React Native applies the whole prop batch before rebuilding the menu.
- (void)didSetProps:(NSArray<NSString *> *)changedProps { [self render]; }
// The menu always shows the items React Native last gave it; a choice only reports their id.
- (void)render
{
  NSMenu *menu = UnwiredMenuOf(@"", self.sections ?: @[], self,
                               self.destructiveColor ?: NSColor.systemRedColor);
  NSMenuItem *shown = [[NSMenuItem alloc] initWithTitle:self.text ?: @"" action:nil keyEquivalent:@""];
  if (self.symbol.length > 0) {
    shown.image = [NSImage imageWithSystemSymbolName:self.symbol accessibilityDescription:nil];
    if (self.toolbar) {
      // Drawn as UnwiredSymbolView draws the toolbar's buttons.
      shown.image = UnwiredSymbolImage(self.symbol, 14, NSFontWeightRegular, NO);
    }
  }
  // A pull-down shows its first item, which its menu leaves out.
  _button.pullsDown = self.pullsDown;
  _button.bordered = !self.toolbar && !self.borderless;
  _button.imagePosition = self.toolbar ? NSImageOnly : NSImageLeft;
  _button.contentTintColor = self.toolbar ? NSColor.labelColor : nil;
  if (_button.pullsDown) [menu insertItem:shown atIndex:0];
  _button.menu = menu;
  NSPopUpButtonCell *cell = _button.cell;
  cell.usesItemFromMenu = _button.pullsDown;
  if (self.toolbar) {
    cell.arrowPosition = NSPopUpNoArrow;
  } else {
    cell.arrowPosition = _button.pullsDown ? NSPopUpArrowAtBottom : NSPopUpArrowAtCenter;
  }
  if (!_button.pullsDown) {
    NSInteger checked = [menu.itemArray indexOfObjectPassingTest:^BOOL(NSMenuItem *item, NSUInteger i, BOOL *stop) {
      return item.state == NSControlStateValueOn;
    }];
    [_button selectItemAtIndex:checked == NSNotFound ? -1 : checked];
    cell.menuItem = shown;
    // With no item checked, AppKit reports its first item; VoiceOver reads the shown title instead.
    _button.accessibilityValue = shown.title;
  }
}
// AppKit selects the chosen item after this action, so the shown items return once it has.
- (void)select:(NSMenuItem *)sender
{
  if (self.onSelect) self.onSelect(@{@"id": sender.representedObject});
  dispatch_async(dispatch_get_main_queue(), ^{ [self render]; });
}
@end

// A split button that AppKit draws, focuses and tracks: its first segment shows `text` and `symbol`
// and sends onPress; its second shows the menu indicator after an optional `menuText` and drops
// the items below itself. AppKit's NSComboButton draws the same control but cannot name a choice
// on its arrow side. React Native macOS 0.83.0 has no split button; remove this view when it
// offers one.
@interface UnwiredSplitButtonView : NSView
@property (nonatomic, copy) NSArray<NSDictionary *> *sections;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) NSString *symbol;
@property (nonatomic, copy) NSString *menuText;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSString *menuLabel;
@property (nonatomic, copy) NSColor *destructiveColor;
@property (nonatomic) BOOL enabled;
@property (nonatomic, copy) RCTDirectEventBlock onPress;
@property (nonatomic, copy) RCTDirectEventBlock onSelect;
@end

@implementation UnwiredSplitButtonView {
  NSSegmentedControl *_control;
  NSMenu *_menu;
}
- (instancetype)initWithFrame:(NSRect)frame
{
  if ((self = [super initWithFrame:frame])) {
    _enabled = YES;
    _control = [NSSegmentedControl segmentedControlWithLabels:@[@"", @""]
                                                 trackingMode:NSSegmentSwitchTrackingMomentary
                                                       target:self
                                                       action:@selector(press:)];
    _control.frame = self.bounds;
    _control.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    // A segment's own menu opens only on press and hold, so the arrow opens it on a click.
    [_control setShowsMenuIndicator:YES forSegment:1];
    [self addSubview:_control];
  }
  return self;
}
- (BOOL)isAccessibilityElement { return NO; }
// React Native applies the whole prop batch before rebuilding the menu.
- (void)didSetProps:(NSArray<NSString *> *)changedProps
{
  [_control setLabel:self.text ?: @"" forSegment:0];
  [_control setImage:self.symbol.length > 0 ? [NSImage imageWithSystemSymbolName:self.symbol accessibilityDescription:nil] : nil
          forSegment:0];
  [_control setLabel:self.menuText ?: @"" forSegment:1];
  _menu = UnwiredMenuOf(@"", self.sections ?: @[], self, self.destructiveColor ?: NSColor.systemRedColor);
  _control.enabled = self.enabled;
  // VoiceOver reads each segment as a button; the arrow has no title of its own. The control
  // stays a group around them however it is hidden, so it is named for its title.
  _control.accessibilityLabel = self.text;
  NSArray *segments = _control.cell.accessibilityChildren;
  [segments.firstObject setAccessibilityLabel:self.label];
  [segments.lastObject setAccessibilityLabel:self.menuLabel];
}
- (void)press:(NSSegmentedControl *)sender
{
  if (sender.selectedSegment == 0) {
    if (self.onPress) self.onPress(@{});
    return;
  }
  if (sender.selectedSegment != 1) return;
  NSRect arrow = [_control convertRect:[self.window convertRectFromScreen:[_control.cell.accessibilityChildren.lastObject accessibilityFrame]]
                              fromView:nil];
  NSRect bounds = _control.bounds;
  CGFloat bottom = _control.isFlipped ? NSMaxY(bounds) : NSMinY(bounds);
  [_menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMinX(arrow), bottom) inView:_control];
}
- (void)select:(NSMenuItem *)sender
{
  if (self.onSelect) self.onSelect(@{@"id": sender.representedObject});
}
@end

// A question in a sheet on its anchor's window, answering the chosen button's index. React Native
// macOS's Alert asks over the key window and cannot withdraw a question its asker no longer owns.
@interface UnwiredAlert : NSObject <RCTBridgeModule>
@property (nonatomic, readonly) NSMutableDictionary<NSNumber *, NSAlert *> *shown;
@end

@implementation UnwiredAlert
@synthesize viewRegistry_DEPRECATED = _viewRegistry_DEPRECATED;
RCT_EXPORT_MODULE()

- (instancetype)init
{
  if ((self = [super init])) _shown = [NSMutableDictionary dictionary];
  return self;
}

- (dispatch_queue_t)methodQueue { return dispatch_get_main_queue(); }

// A complete selectable text, such as a link's destination, that scrolls beyond a few lines: an
// alert's own text grows the sheet past the screen.
static NSScrollView *UnwiredPassage(NSString *text)
{
  NSScrollView *scroll = [NSTextView scrollableTextView];
  scroll.drawsBackground = NO;
  scroll.frame = NSMakeRect(0, 0, 220, 1);
  NSTextView *view = scroll.documentView;
  view.editable = NO;
  view.drawsBackground = NO;
  view.alignment = NSTextAlignmentCenter;
  view.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
  view.textColor = NSColor.labelColor;
  view.textContainerInset = NSZeroSize;
  view.textContainer.lineFragmentPadding = 0;
  view.string = text;
  [view.layoutManager ensureLayoutForTextContainer:view.textContainer];
  CGFloat height = [view.layoutManager usedRectForTextContainer:view.textContainer].size.height;
  scroll.frame = NSMakeRect(0, 0, 220, MIN(ceil(height), 120));
  return scroll;
}

// The first button is the default. `cancel`, the last unless given, answers Escape, and
// `destructive` reads as destructive. A `symbol` replaces the app icon, and a `passage` shows
// below the detail. A `field` placeholder adds a focused text field holding any `text`, and the
// answer becomes `{ index, text }`.
RCT_EXPORT_METHOD(show:(nonnull NSNumber *)anchor
                  request:(nonnull NSNumber *)request
                  question:(NSDictionary *)question
                  resolve:(RCTPromiseResolveBlock)resolve
                  reject:(RCTPromiseRejectBlock)reject)
{
  NSWindow *window = [self.viewRegistry_DEPRECATED viewForReactTag:anchor].window;
  if (window == nil) {
    resolve([NSNull null]);
    return;
  }
  NSArray<NSString *> *buttons = [RCTConvert NSStringArray:question[@"buttons"]];
  NSAlert *alert = [NSAlert new];
  alert.messageText = UnwiredBridgeText(question[@"title"]);
  alert.informativeText = UnwiredBridgeText(question[@"detail"]);
  for (NSString *button in buttons) [alert addButtonWithTitle:UnwiredBridgeText(button)];
  // An index beyond the buttons marks none.
  NSInteger cancel = UnwiredBridgeIndex(RCTNilIfNull(question[@"cancel"]) ?: @((NSInteger)buttons.count - 1),
                                        alert.buttons.count);
  NSInteger destructive = UnwiredBridgeIndex(question[@"destructive"], alert.buttons.count);
  if (destructive != NSNotFound) alert.buttons[destructive].hasDestructiveAction = YES;
  NSDictionary *symbol = RCTNilIfNull(question[@"symbol"]);
  if (symbol != nil) {
    NSColor *color = UnwiredColor(symbol[@"color"]) ?: NSColor.labelColor;
    NSColor *tile = UnwiredColor(RCTNilIfNull(symbol[@"tile"]));
    // On a tile every layer in the one colour, or the outline alone: a device's second layer is its screen.
    NSImageSymbolConfiguration *look = [[NSImageSymbolConfiguration configurationWithPointSize:tile ? 21 : 40 weight:NSFontWeightRegular]
        configurationByApplyingConfiguration:tile
            ? [NSImageSymbolConfiguration configurationWithPaletteColors:[RCTNilIfNull(symbol[@"outline"]) boolValue]
                                                                            ? @[color, NSColor.clearColor]
                                                                            : @[color]]
            : [NSImageSymbolConfiguration configurationWithHierarchicalColor:color]];
    NSImage *icon = [[NSImage imageWithSystemSymbolName:[RCTConvert NSString:symbol[@"name"]] accessibilityDescription:nil]
        imageWithSymbolConfiguration:look];
    // The frames' 56pt tile, inside the 64pt that AppKit scales an alert's icon to.
    alert.icon = tile == nil ? icon : [NSImage imageWithSize:NSMakeSize(64, 64) flipped:NO drawingHandler:^BOOL(NSRect bounds) {
      [tile set];
      [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(bounds, 4, 4) xRadius:14 yRadius:14] fill];
      NSSize size = icon.size;
      [icon drawInRect:NSMakeRect(32 - size.width / 2, 32 - size.height / 2, size.width, size.height)];
      return YES;
    }];
  }
  if (RCTNilIfNull(question[@"passage"])) alert.accessoryView = UnwiredPassage(UnwiredBridgeText(question[@"passage"]));
  NSTextField *field = nil;
  if (RCTNilIfNull(question[@"field"])) {
    field = [NSTextField textFieldWithString:RCTNilIfNull(question[@"text"]) ? UnwiredBridgeText(question[@"text"]) : @""];
    field.placeholderString = [RCTConvert NSString:question[@"field"]];
    field.accessibilityLabel = field.placeholderString;
    field.frame = NSMakeRect(0, 0, 220, NSHeight(field.frame));
    alert.accessoryView = field;
  }
  // A first Cancel is also the default. AppKit gives a button titled Cancel Escape in place of
  // Return, so it takes Return here, and its sheet maps Escape to it whatever its title.
  id escape = nil;
  if (cancel == 0) {
    alert.buttons.firstObject.keyEquivalent = @"\r";
    __weak NSAlert *asked = alert;
    escape = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
      if (event.window != asked.window || ![event.charactersIgnoringModifiers isEqualToString:@"\033"]) return event;
      [asked.buttons.firstObject performClick:nil];
      return nil;
    }];
  } else if (cancel != NSNotFound) {
    alert.buttons[cancel].keyEquivalent = @"\033";
  }
  self.shown[request] = alert;
  [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
    if (escape != nil) [NSEvent removeMonitor:escape];
    [self.shown removeObjectForKey:request];
    NSInteger index = response - NSAlertFirstButtonReturn;
    if (index < 0 || index >= (NSInteger)buttons.count) resolve([NSNull null]);
    else resolve(field != nil ? @{@"index": @(index), @"text": field.stringValue} : @(index));
  }];
  // The passage would take focus and swallow Return; the alert itself keeps it, as without one.
  // A field takes focus, and Return in it still chooses the default button.
  if (alert.accessoryView != nil) [alert.window makeFirstResponder:field];
}

// Withdraws a question whose asker has moved on; it answers nothing.
RCT_EXPORT_METHOD(retire:(nonnull NSNumber *)request)
{
  NSWindow *sheet = self.shown[request].window;
  [sheet.sheetParent endSheet:sheet returnCode:NSModalResponseAbort];
}
@end
#endif

#if !TARGET_OS_OSX
// A pull-down button whose system menu opens on tap, with the same items as the context menu.
// Its React content draws the label and passes touches to UIButton's primary action menu. The
// Mac drops the same menu below its control through UnwiredMenu.
@interface UnwiredMenuButtonView : UIButton
@property (nonatomic, copy) NSArray<NSDictionary *> *sections;
@property (nonatomic, copy) RCTDirectEventBlock onSelect;
@property (nonatomic) BOOL alignMenuToRowEnd;
@property (nonatomic, weak) UIView *presentedMenuRow;
@end

@implementation UnwiredMenuButtonView
- (instancetype)initWithFrame:(CGRect)frame
{
  if ((self = [super initWithFrame:frame])) {
    self.showsMenuAsPrimaryAction = YES;
  }
  return self;
}

- (void)setAlignMenuToRowEnd:(BOOL)alignMenuToRowEnd
{
  _alignMenuToRowEnd = alignMenuToRowEnd;
  self.preferredMenuElementOrder = alignMenuToRowEnd
    ? UIContextMenuConfigurationElementOrderFixed
    : UIContextMenuConfigurationElementOrderAutomatic;
}

- (UIView *)alignedMenuRow
{
  UIView *glass = self.alignMenuToRowEnd ? self.superview : nil;
  while (glass && ![glass isKindOfClass:UIVisualEffectView.class]) {
    glass = glass.superview;
  }
  // The glass's host view sits in the controls row, which React Native keeps as a native view
  // (collapsable={false} on iPhone's PhoneControls).
  return glass.superview.superview;
}

- (UITargetedPreview *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                                configuration:(UIContextMenuConfiguration *)configuration
        highlightPreviewForItemWithIdentifier:(id<NSCopying>)identifier
{
  UIView *row = [self alignedMenuRow];
  if (!row) {
    // Other menu buttons keep UIKit's own highlight preview.
    if ([UIButton instancesRespondToSelector:_cmd]) {
      return [super contextMenuInteraction:interaction configuration:configuration
                     highlightPreviewForItemWithIdentifier:identifier];
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    SEL legacy = @selector(contextMenuInteraction:previewForHighlightingMenuWithConfiguration:);
    return [UIButton instancesRespondToSelector:legacy]
      ? [super contextMenuInteraction:interaction previewForHighlightingMenuWithConfiguration:configuration]
      : nil;
#pragma clang diagnostic pop
  }

  // A preview from inside the glass is confined to its bounds. Use the row
  // for menu placement while the actual button stays inside interactive glass.
  CGRect frame = [self convertRect:self.bounds toView:row];
  if (self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft) {
    frame.size.width = CGRectGetMaxX(frame) - CGRectGetMinX(row.bounds);
    frame.origin.x = CGRectGetMinX(row.bounds);
  } else {
    frame.size.width = CGRectGetMaxX(row.bounds) - CGRectGetMinX(frame);
  }
  // Keep the clear preview at the menu's attachment edge.
  // UIKit ends the menu 2pt below the preview, so the strip sits 2pt above the row's bottom.
  frame.size.height = 2;
  frame.origin.y = CGRectGetMaxY(row.bounds) - frame.size.height;
  // A clear stand-in of that size, so the row's own controls do not move with the preview.
  UIView *anchor = [[UIView alloc] initWithFrame:(CGRect){CGPointZero, frame.size}];
  UIPreviewParameters *parameters = [UIPreviewParameters new];
  parameters.backgroundColor = UIColor.clearColor;
  UIPreviewTarget *target = [[UIPreviewTarget alloc] initWithContainer:row
      center:CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame))];
  return [[UITargetedPreview alloc] initWithView:anchor parameters:parameters target:target];
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction
  willDisplayMenuForConfiguration:(UIContextMenuConfiguration *)configuration
                        animator:(id<UIContextMenuInteractionAnimating>)animator
{
  [super contextMenuInteraction:interaction willDisplayMenuForConfiguration:configuration animator:animator];
  self.presentedMenuRow = [self alignedMenuRow];
  // Hide any part of the controls that UIKit leaves below the menu.
  self.presentedMenuRow.hidden = YES;
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction
        willEndForConfiguration:(UIContextMenuConfiguration *)configuration
                        animator:(id<UIContextMenuInteractionAnimating>)animator
{
  [super contextMenuInteraction:interaction willEndForConfiguration:configuration animator:animator];
  self.presentedMenuRow.hidden = NO;
  self.presentedMenuRow = nil;
}

- (void)setSections:(NSArray<NSDictionary *> *)sections
{
  _sections = [sections copy];
  __weak UnwiredMenuButtonView *weakSelf = self;
  self.menu = UnwiredMenu(_sections, ^(NSString *identifier) {
    if (weakSelf.onSelect) weakSelf.onSelect(@{@"id": identifier});
  });
}
@end

// UIKit asks for the status bar style again when iOS changes appearance, but not when the app
// overrides it; Settings › Appearance asks here.
@interface UnwiredStatusBar : NSObject <RCTBridgeModule>
@end

@implementation UnwiredStatusBar
RCT_EXPORT_MODULE()

- (dispatch_queue_t)methodQueue { return dispatch_get_main_queue(); }

RCT_EXPORT_METHOD(refresh)
{
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (![scene isKindOfClass:UIWindowScene.class]) continue;
    for (UIWindow *window in ((UIWindowScene *)scene).windows) {
      [window.rootViewController setNeedsStatusBarAppearanceUpdate];
    }
  }
}
@end
#endif

#if !TARGET_OS_OSX
// A hardware keyboard's Up and Down Arrow while `enabled`, ahead of the text view inside, which
// would move its caret: the iPad body's Recipient Suggestions move their highlight with them. Tab
// and Shift-Tab while `tabs`, ahead of the text view, which would type a tab: they indent and
// outdent list items. Only Tab while `forwardTab`, and only Shift-Tab while `backTab`: they move
// between the iPad composer's body and its signature. Escape, or Command-period, while `escape`: it closes the body's Slash
// Command Menu. Command-[ while `back`: it leaves an iPad Settings detail, which takes the keys once
// its text field stops editing. Down Arrow from the last line of the text view inside while `down`:
// it moves from the composer's body into its signature. Command-Z and Shift-Command-Z while `undo`,
// ahead of the text view's own undo: they step through the composer's Draft history. Command-K
// while `palette`, from anywhere inside, and from anywhere in its window with no field focused: it
// opens the Command Palette. J and K while `messages`, from anywhere in its window with no field
// focused and nothing presented over it: they open the next and previous message. R, Shift-R and F
// while `responses`, the same way: they start a Reply, Reply All or Forward. E, Delete and
// Shift-L while `organize`, the same way: they archive, delete and pin. V while `move`, the
// same way: it opens the Command Palette at Move to…'s choices. Command-F, Command-1 and Command-N
// while `inboxKeys`, from anywhere in its window with nothing presented over it, also while a pushed
// reader takes this view out of the window: they open search, show All Inboxes and start a New
// Message. Command-Z while `inboxKeys` the same way, but not ahead of a focused field: it runs the
// Undo toast.
// Command-A, Escape (or Command-period), Shift-Down and Shift-Up while `selectionKeys`, from
// anywhere in its window with nothing presented over it, Command-A and the Shift arrows not ahead of
// a focused field: they select every message, end selecting and extend the selection down or up.
// The window takes them only then, leaving Escape to popovers and sheets otherwise.
// Command-Return while `send`, from anywhere inside: it sends the composer's Draft.
@interface UnwiredArrowKeysView : UIView
@property (nonatomic) BOOL enabled;
@property (nonatomic) BOOL tabs;
@property (nonatomic) BOOL forwardTab;
@property (nonatomic) BOOL backTab;
@property (nonatomic) BOOL escape;
@property (nonatomic, copy) RCTDirectEventBlock onArrow;
@property (nonatomic, copy) RCTDirectEventBlock onTab;
@property (nonatomic, copy) RCTDirectEventBlock onEscape;
@property (nonatomic) BOOL handlesReturn;
@property (nonatomic, copy) RCTDirectEventBlock onReturn;
@property (nonatomic) BOOL back;
@property (nonatomic, copy) RCTDirectEventBlock onBack;
@property (nonatomic) BOOL down;
@property (nonatomic, copy) RCTDirectEventBlock onDown;
@property (nonatomic) BOOL undo;
@property (nonatomic, copy) RCTDirectEventBlock onUndo;
@property (nonatomic) BOOL palette;
@property (nonatomic, copy) RCTDirectEventBlock onPalette;
@property (nonatomic) BOOL messages;
@property (nonatomic, copy) RCTDirectEventBlock onMessage;
@property (nonatomic) BOOL move;
@property (nonatomic, copy) RCTDirectEventBlock onMove;
@property (nonatomic) BOOL responses;
@property (nonatomic, copy) RCTDirectEventBlock onResponse;
@property (nonatomic) BOOL organize;
@property (nonatomic, copy) RCTDirectEventBlock onOrganize;
@property (nonatomic) BOOL inboxKeys;
@property (nonatomic, copy) RCTDirectEventBlock onInboxKey;
@property (nonatomic, readonly) UIWindow *inboxKeyWindow;
@property (nonatomic) BOOL selectionKeys;
@property (nonatomic, copy) RCTDirectEventBlock onSelectionKey;
@property (nonatomic) BOOL send;
@property (nonatomic, copy) RCTDirectEventBlock onSend;
@end

static UITextView *UnwiredEditingTextView(UIView *view)
{
  if ([view isKindOfClass:UITextView.class] && view.isFirstResponder) return (UITextView *)view;
  for (UIView *child in view.subviews) {
    UITextView *found = UnwiredEditingTextView(child);
    if (found) return found;
  }
  return nil;
}

@interface UIViewController (UnwiredPaletteKey)
- (void)unwiredPaletteKey:(UIKeyCommand *)command;
- (void)unwiredMessageKey:(UIKeyCommand *)command;
- (void)unwiredMoveKey:(UIKeyCommand *)command;
- (void)unwiredResponseKey:(UIKeyCommand *)command;
- (void)unwiredOrganizeKey:(UIKeyCommand *)command;
- (void)unwiredInboxKey:(UIKeyCommand *)command;
- (void)unwiredSelectionKey:(UIKeyCommand *)command;
@end

// The views in a window with `palette` set, the window's own and any sheet's.
static NSHashTable<UnwiredArrowKeysView *> *UnwiredPaletteViews;
// The views in a window with `messages` set.
static NSHashTable<UnwiredArrowKeysView *> *UnwiredMessageViews;
// The views in a window with `move` set.
static NSHashTable<UnwiredArrowKeysView *> *UnwiredMoveViews;
// The views in a window with `responses` set.
static NSHashTable<UnwiredArrowKeysView *> *UnwiredResponseViews;
// The views in a window with `organize` set.
static NSHashTable<UnwiredArrowKeysView *> *UnwiredOrganizeViews;
// The views in a window with `inboxKeys` set.
static NSHashTable<UnwiredArrowKeysView *> *UnwiredInboxKeyViews;
// The views in a window with `selectionKeys` set.
static NSHashTable<UnwiredArrowKeysView *> *UnwiredSelectionViews;

// Command-K with no field focused reaches no view, yet every view, sheet and popover in a window
// passes the keys it does not take up to the window's root view controller. That controller hands
// Command-K to a `palette` view in its window, without taking the keys from a popover's Escape, and
// J and K to a `messages` view, R, Shift-R and F to a `responses` view, E, Delete and Shift-L to
// an `organize` view, V to a `move` view, Command-F, Command-1, Command-N and Command-Z to an
// `inboxKeys` view, and Command-A, Escape, Shift-Down and Shift-Up to a `selectionKeys` view.
static void UnwiredAddRootKey(UIWindow *window, NSString *input, UIKeyModifierFlags flags, SEL action)
{
  UIViewController *root = window.rootViewController;
  for (UIKeyCommand *command in root.keyCommands) {
    if (command.action == action && [command.input isEqualToString:input] && command.modifierFlags == flags) return;
  }
  UIKeyCommand *command = [UIKeyCommand keyCommandWithInput:input modifierFlags:flags action:action];
  // A letter without Command, Shift-R included, leaves typing to a focused field, and Command-Z
  // and Command-A leave a focused field its own undo and Select All.
  command.wantsPriorityOverSystemBehavior = (flags & UIKeyModifierCommand) != 0 && ![input isEqualToString:@"z"] && ![input isEqualToString:@"a"];
  [root addKeyCommand:command];
}

static void UnwiredRemoveRootKeys(UIWindow *window, SEL action)
{
  UIViewController *root = window.rootViewController;
  for (UIKeyCommand *command in root.keyCommands) {
    if (command.action == action) [root removeKeyCommand:command];
  }
}

@implementation UnwiredArrowKeysView {
  BOOL _fieldEditing;
  // The window given Command-A and Escape for this view.
  __weak UIWindow *_selectionWindow;
}

- (BOOL)canBecomeFirstResponder { return self.handlesReturn || self.back; }

- (void)updateResponder
{
  if (self.canBecomeFirstResponder && self.window && !self.isFirstResponder) {
    [self becomeFirstResponder];
  } else if ((!self.canBecomeFirstResponder || !self.window) && self.isFirstResponder) {
    [self resignFirstResponder];
  }
}

- (void)updatePalette
{
  if (!UnwiredPaletteViews) UnwiredPaletteViews = [NSHashTable weakObjectsHashTable];
  if (self.palette && self.window) {
    [UnwiredPaletteViews addObject:self];
    UnwiredAddRootKey(self.window, @"k", UIKeyModifierCommand, @selector(unwiredPaletteKey:));
  } else {
    [UnwiredPaletteViews removeObject:self];
  }
  if (!UnwiredMessageViews) UnwiredMessageViews = [NSHashTable weakObjectsHashTable];
  if (self.messages && self.window) {
    [UnwiredMessageViews addObject:self];
    for (NSString *input in @[@"j", @"k"]) {
      UnwiredAddRootKey(self.window, input, 0, @selector(unwiredMessageKey:));
    }
  } else {
    [UnwiredMessageViews removeObject:self];
  }
  if (!UnwiredMoveViews) UnwiredMoveViews = [NSHashTable weakObjectsHashTable];
  if (self.move && self.window) {
    [UnwiredMoveViews addObject:self];
    UnwiredAddRootKey(self.window, @"v", 0, @selector(unwiredMoveKey:));
  } else {
    [UnwiredMoveViews removeObject:self];
  }
  if (!UnwiredResponseViews) UnwiredResponseViews = [NSHashTable weakObjectsHashTable];
  if (self.responses && self.window) {
    [UnwiredResponseViews addObject:self];
    UnwiredAddRootKey(self.window, @"r", 0, @selector(unwiredResponseKey:));
    UnwiredAddRootKey(self.window, @"r", UIKeyModifierShift, @selector(unwiredResponseKey:));
    UnwiredAddRootKey(self.window, @"f", 0, @selector(unwiredResponseKey:));
  } else {
    [UnwiredResponseViews removeObject:self];
  }
  if (!UnwiredOrganizeViews) UnwiredOrganizeViews = [NSHashTable weakObjectsHashTable];
  if (self.organize && self.window) {
    [UnwiredOrganizeViews addObject:self];
    UnwiredAddRootKey(self.window, @"e", 0, @selector(unwiredOrganizeKey:));
    UnwiredAddRootKey(self.window, UIKeyInputDelete, 0, @selector(unwiredOrganizeKey:));
    UnwiredAddRootKey(self.window, @"l", UIKeyModifierShift, @selector(unwiredOrganizeKey:));
  } else {
    [UnwiredOrganizeViews removeObject:self];
  }
  if (!UnwiredInboxKeyViews) UnwiredInboxKeyViews = [NSHashTable weakObjectsHashTable];
  if (self.inboxKeys) {
    // Also out of the window, where a pushed reader keeps a view it covers.
    [UnwiredInboxKeyViews addObject:self];
    for (NSString *input in self.window ? @[@"f", @"1", @"n", @"z"] : @[]) {
      UnwiredAddRootKey(self.window, input, UIKeyModifierCommand, @selector(unwiredInboxKey:));
    }
  } else {
    [UnwiredInboxKeyViews removeObject:self];
  }
  if (!UnwiredSelectionViews) UnwiredSelectionViews = [NSHashTable weakObjectsHashTable];
  UIWindow *selectionWindow = _selectionWindow;
  if (self.selectionKeys && self.window) {
    [UnwiredSelectionViews addObject:self];
    _selectionWindow = self.window;
    UnwiredAddRootKey(self.window, @"a", UIKeyModifierCommand, @selector(unwiredSelectionKey:));
    UnwiredAddRootKey(self.window, UIKeyInputEscape, 0, @selector(unwiredSelectionKey:));
    UnwiredAddRootKey(self.window, UIKeyInputDownArrow, UIKeyModifierShift, @selector(unwiredSelectionKey:));
    UnwiredAddRootKey(self.window, UIKeyInputUpArrow, UIKeyModifierShift, @selector(unwiredSelectionKey:));
  } else {
    [UnwiredSelectionViews removeObject:self];
    _selectionWindow = nil;
  }
  // A window keeps the keys while another view there takes them.
  if (selectionWindow && selectionWindow != _selectionWindow) {
    for (UnwiredArrowKeysView *view in UnwiredSelectionViews) {
      if (view.window == selectionWindow) return;
    }
    UnwiredRemoveRootKeys(selectionWindow, @selector(unwiredSelectionKey:));
  }
}

- (void)setPalette:(BOOL)palette
{
  _palette = palette;
  [self updatePalette];
}

- (void)setMessages:(BOOL)messages
{
  _messages = messages;
  [self updatePalette];
}

- (void)setMove:(BOOL)move
{
  _move = move;
  [self updatePalette];
}

- (void)setResponses:(BOOL)responses
{
  _responses = responses;
  [self updatePalette];
}

- (void)setOrganize:(BOOL)organize
{
  _organize = organize;
  [self updatePalette];
}

- (void)setInboxKeys:(BOOL)inboxKeys
{
  _inboxKeys = inboxKeys;
  [self updatePalette];
}

- (void)setSelectionKeys:(BOOL)selectionKeys
{
  _selectionKeys = selectionKeys;
  [self updatePalette];
}

- (void)didMoveToWindow
{
  [super didMoveToWindow];
  [self updateResponder];
  [self updatePalette];
}

- (void)setHandlesReturn:(BOOL)handlesReturn
{
  _handlesReturn = handlesReturn;
  [self updateResponder];
}

- (void)setBack:(BOOL)back
{
  if (_back == back) return;
  _back = back;
  for (NSNotificationName name in @[UITextFieldTextDidBeginEditingNotification, UITextFieldTextDidEndEditingNotification]) {
    if (back) {
      [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(fieldEditing:) name:name object:nil];
    } else {
      [NSNotificationCenter.defaultCenter removeObserver:self name:name object:nil];
    }
  }
  [self updateResponder];
}

- (void)fieldEditing:(NSNotification *)notification
{
  _fieldEditing = [notification.name isEqualToString:UITextFieldTextDidBeginEditingNotification];
  // The field is still resigning, and another may take over.
  dispatch_async(dispatch_get_main_queue(), ^{
    if (self.back && !self->_fieldEditing) [self updateResponder];
  });
}

- (NSArray<UIKeyCommand *> *)keyCommands
{
  NSMutableArray<UIKeyCommand *> *commands = [NSMutableArray array];
  if (self.enabled) {
    for (NSString *input in @[UIKeyInputUpArrow, UIKeyInputDownArrow]) {
      UIKeyCommand *command = [UIKeyCommand keyCommandWithInput:input modifierFlags:0 action:@selector(arrow:)];
      command.wantsPriorityOverSystemBehavior = YES;
      [commands addObject:command];
    }
  }
  if (self.down && !self.enabled) {
    UIKeyCommand *command = [UIKeyCommand keyCommandWithInput:UIKeyInputDownArrow modifierFlags:0 action:@selector(downKey:)];
    command.wantsPriorityOverSystemBehavior = YES;
    [commands addObject:command];
  }
  if (self.undo) {
    for (NSNumber *flags in @[@(UIKeyModifierCommand), @(UIKeyModifierCommand | UIKeyModifierShift)]) {
      UIKeyCommand *command = [UIKeyCommand keyCommandWithInput:@"z" modifierFlags:flags.integerValue action:@selector(undoKey:)];
      command.wantsPriorityOverSystemBehavior = YES;
      [commands addObject:command];
    }
  }
  NSMutableArray<NSNumber *> *tabFlags = [NSMutableArray array];
  if (self.tabs || self.forwardTab) [tabFlags addObject:@0];
  if (self.tabs || self.backTab) [tabFlags addObject:@(UIKeyModifierShift)];
  for (NSNumber *flags in tabFlags) {
    UIKeyCommand *command = [UIKeyCommand keyCommandWithInput:@"\t" modifierFlags:flags.integerValue action:@selector(tab:)];
    command.wantsPriorityOverSystemBehavior = YES;
    [commands addObject:command];
  }
  if (self.escape) {
    UIKeyCommand *command = [UIKeyCommand keyCommandWithInput:UIKeyInputEscape modifierFlags:0 action:@selector(escapeKey:)];
    command.wantsPriorityOverSystemBehavior = YES;
    [commands addObject:command];
  }
  if (self.handlesReturn) {
    UIKeyCommand *command = [UIKeyCommand keyCommandWithInput:@"\r" modifierFlags:0 action:@selector(returnKey:)];
    command.wantsPriorityOverSystemBehavior = YES;
    [commands addObject:command];
  }
  if (self.back) {
    UIKeyCommand *command = [UIKeyCommand keyCommandWithInput:@"[" modifierFlags:UIKeyModifierCommand action:@selector(backKey:)];
    command.wantsPriorityOverSystemBehavior = YES;
    [commands addObject:command];
  }
  if (self.palette) {
    UIKeyCommand *command = [UIKeyCommand keyCommandWithInput:@"k" modifierFlags:UIKeyModifierCommand action:@selector(paletteKey:)];
    command.wantsPriorityOverSystemBehavior = YES;
    [commands addObject:command];
  }
  if (self.send) {
    UIKeyCommand *command = [UIKeyCommand keyCommandWithInput:@"\r" modifierFlags:UIKeyModifierCommand action:@selector(sendKey:)];
    command.wantsPriorityOverSystemBehavior = YES;
    [commands addObject:command];
  }
  return commands;
}

// Down Arrow on any other line moves the caret, as the text view does. Command-Return and Command-K
// go past a view inside without `send` or `palette` to the one that takes them.
- (BOOL)canPerformAction:(SEL)action withSender:(id)sender
{
  if (action == @selector(sendKey:)) return self.send;
  if (action == @selector(paletteKey:)) return self.palette;
  if (action != @selector(downKey:)) return [super canPerformAction:action withSender:sender];
  UITextView *text = UnwiredEditingTextView(self);
  UITextRange *selected = text.selectedTextRange;
  if (!selected) return NO;
  CGRect caret = [text caretRectForPosition:selected.end];
  CGRect last = [text caretRectForPosition:text.endOfDocument];
  return CGRectGetMidY(caret) >= CGRectGetMinY(last);
}

- (void)downKey:(UIKeyCommand *)command
{
  if (self.onDown) self.onDown(@{});
}

- (void)undoKey:(UIKeyCommand *)command
{
  if (self.onUndo) self.onUndo(@{@"redo": @((command.modifierFlags & UIKeyModifierShift) != 0)});
}

- (void)backKey:(UIKeyCommand *)command
{
  if (self.onBack) self.onBack(@{});
}

// The window whose keys this view takes: its own or, while a pushed screen such as iPhone's reader
// takes it out of the window, that of the nearest navigation still in one, which a collapsed split
// nests in another. An unmounted view has neither.
- (UIWindow *)inboxKeyWindow
{
  if (self.window) return self.window;
  for (UIResponder *responder = self.nextResponder; responder != nil; responder = responder.nextResponder) {
    if (![responder isKindOfClass:[UIViewController class]]) continue;
    UIWindow *window = ((UIViewController *)responder).navigationController.viewIfLoaded.window;
    if (window) return window;
  }
  return nil;
}

- (void)paletteKey:(UIKeyCommand *)command
{
  if (self.onPalette) self.onPalette(@{});
}

- (void)sendKey:(UIKeyCommand *)command
{
  if (self.onSend) self.onSend(@{});
}

- (void)returnKey:(UIKeyCommand *)command
{
  if (self.onReturn) self.onReturn(@{});
}

- (void)escapeKey:(UIKeyCommand *)command
{
  if (self.onEscape) self.onEscape(@{});
}

- (void)arrow:(UIKeyCommand *)command
{
  if (!self.onArrow) return;
  self.onArrow(@{@"key": [command.input isEqualToString:UIKeyInputUpArrow] ? @"ArrowUp" : @"ArrowDown"});
}

- (void)tab:(UIKeyCommand *)command
{
  if (!self.onTab) return;
  self.onTab(@{@"shift": @((command.modifierFlags & UIKeyModifierShift) != 0)});
}
@end

@implementation UIViewController (UnwiredPaletteKey)
- (void)unwiredPaletteKey:(UIKeyCommand *)command
{
  UIWindow *window = self.viewIfLoaded.window;
  for (UnwiredArrowKeysView *view in UnwiredPaletteViews) {
    if (view.palette && view.window == window) {
      [view paletteKey:command];
      return;
    }
  }
}

- (void)unwiredMessageKey:(UIKeyCommand *)command
{
  UIWindow *window = self.viewIfLoaded.window;
  if (self.presentedViewController) return;
  for (UnwiredArrowKeysView *view in UnwiredMessageViews) {
    if (view.messages && view.window == window) {
      if (view.onMessage) view.onMessage(@{@"next": @([command.input isEqualToString:@"j"])});
      return;
    }
  }
}

- (void)unwiredMoveKey:(UIKeyCommand *)command
{
  UIWindow *window = self.viewIfLoaded.window;
  if (self.presentedViewController) return;
  for (UnwiredArrowKeysView *view in UnwiredMoveViews) {
    if (view.move && view.window == window) {
      if (view.onMove) view.onMove(@{});
      return;
    }
  }
}

- (void)unwiredResponseKey:(UIKeyCommand *)command
{
  UIWindow *window = self.viewIfLoaded.window;
  if (self.presentedViewController) return;
  NSString *kind = [command.input isEqualToString:@"f"] ? @"forward"
    : (command.modifierFlags & UIKeyModifierShift) ? @"replyAll" : @"reply";
  for (UnwiredArrowKeysView *view in UnwiredResponseViews) {
    if (view.responses && view.window == window) {
      if (view.onResponse) view.onResponse(@{@"kind": kind});
      return;
    }
  }
}

- (void)unwiredOrganizeKey:(UIKeyCommand *)command
{
  UIWindow *window = self.viewIfLoaded.window;
  if (self.presentedViewController) return;
  NSString *kind = [command.input isEqualToString:@"e"] ? @"archive"
    : [command.input isEqualToString:@"l"] ? @"pin" : @"trash";
  for (UnwiredArrowKeysView *view in UnwiredOrganizeViews) {
    if (view.organize && view.window == window) {
      if (view.onOrganize) view.onOrganize(@{@"kind": kind});
      return;
    }
  }
}

- (void)unwiredInboxKey:(UIKeyCommand *)command
{
  UIWindow *window = self.viewIfLoaded.window;
  if (self.presentedViewController) return;
  for (UnwiredArrowKeysView *view in UnwiredInboxKeyViews) {
    if (view.inboxKeys && view.inboxKeyWindow == window) {
      NSDictionary<NSString *, NSString *> *keys = @{@"f": @"search", @"1": @"allInboxes", @"n": @"newMessage", @"z": @"undo"};
      if (view.onInboxKey) view.onInboxKey(@{@"key": keys[command.input]});
      return;
    }
  }
}

- (void)unwiredSelectionKey:(UIKeyCommand *)command
{
  UIWindow *window = self.viewIfLoaded.window;
  if (self.presentedViewController) return;
  for (UnwiredArrowKeysView *view in UnwiredSelectionViews) {
    if (view.selectionKeys && view.window == window) {
      NSDictionary<NSString *, NSString *> *keys = @{@"a": @"selectAll", UIKeyInputDownArrow: @"extendDown", UIKeyInputUpArrow: @"extendUp"};
      if (view.onSelectionKey) view.onSelectionKey(@{@"key": keys[command.input] ?: @"done"});
      return;
    }
  }
}
@end

@interface UnwiredArrowKeysManager : RCTViewManager
@end

@implementation UnwiredArrowKeysManager
RCT_EXPORT_MODULE(UnwiredArrowKeys)
RCT_EXPORT_VIEW_PROPERTY(enabled, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onArrow, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(tabs, BOOL)
RCT_EXPORT_VIEW_PROPERTY(forwardTab, BOOL)
RCT_EXPORT_VIEW_PROPERTY(backTab, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onTab, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(escape, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onEscape, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(handlesReturn, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onReturn, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(back, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onBack, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(down, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onDown, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(undo, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onUndo, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(palette, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onPalette, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(messages, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onMessage, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(move, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onMove, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(responses, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onResponse, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(organize, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onOrganize, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(inboxKeys, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onInboxKey, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(selectionKeys, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onSelectionKey, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(send, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onSend, RCTDirectEventBlock)
- (UIView *)view { return [UnwiredArrowKeysView new]; }
@end
#endif

#if !TARGET_OS_OSX
@interface UnwiredMenuButtonManager : RCTViewManager
@end

@implementation UnwiredMenuButtonManager
RCT_EXPORT_MODULE(UnwiredMenuButton)
RCT_EXPORT_VIEW_PROPERTY(alignMenuToRowEnd, BOOL)
RCT_EXPORT_VIEW_PROPERTY(sections, NSArray)
RCT_EXPORT_VIEW_PROPERTY(enabled, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onSelect, RCTDirectEventBlock)
- (UnwiredPlatformView *)view { return [UnwiredMenuButtonView new]; }
@end
#endif

#if !TARGET_OS_OSX
// Shows the system grabber on the sheet presenting it: React Native's page sheet Modal offers none.
@interface UnwiredSheetGrabberView : UIView
@end

@implementation UnwiredSheetGrabberView
- (void)didMoveToWindow
{
  [super didMoveToWindow];
  for (UIResponder *responder = self; responder; responder = responder.nextResponder) {
    if ([responder isKindOfClass:UIViewController.class]
        && ((UIViewController *)responder).presentingViewController) {
      ((UIViewController *)responder).sheetPresentationController.prefersGrabberVisible = YES;
      return;
    }
  }
}
@end

@interface UnwiredSheetGrabberManager : RCTViewManager
@end

@implementation UnwiredSheetGrabberManager
RCT_EXPORT_MODULE(UnwiredSheetGrabber)
- (UIView *)view { return [UnwiredSheetGrabberView new]; }
@end
#endif

// A decorative symbol: its control carries the accessible label.
@interface UnwiredSymbolManager : RCTViewManager
@end

@implementation UnwiredSymbolManager
RCT_EXPORT_MODULE(UnwiredSymbol)
RCT_EXPORT_VIEW_PROPERTY(name, NSString)
RCT_EXPORT_VIEW_PROPERTY(size, CGFloat)
RCT_EXPORT_VIEW_PROPERTY(symbolScale, NSString)
RCT_EXPORT_VIEW_PROPERTY(semibold, BOOL)
RCT_EXPORT_VIEW_PROPERTY(light, BOOL)
RCT_EXPORT_VIEW_PROPERTY(monochrome, BOOL)
RCT_EXPORT_VIEW_PROPERTY(color, UIColor)
- (UnwiredPlatformView *)view { return [UnwiredSymbolView new]; }
@end

#if TARGET_OS_OSX
// The navigation layer's material, drawn behind the controls laid over it. iOS uses expo-glass-effect.
@interface UnwiredGlassManager : RCTViewManager
@end

@implementation UnwiredGlassManager
RCT_EXPORT_MODULE(UnwiredGlass)
RCT_EXPORT_VIEW_PROPERTY(cornerRadius, CGFloat)
- (UnwiredPlatformView *)view { return [UnwiredGlassView new]; }
@end

@interface UnwiredAppleIDButtonManager : RCTViewManager
@end

@implementation UnwiredAppleIDButtonManager
RCT_EXPORT_MODULE(UnwiredAppleIDButton)
RCT_EXPORT_VIEW_PROPERTY(enabled, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onPress, RCTDirectEventBlock)
- (UnwiredPlatformView *)view { return [UnwiredAppleIDButtonView new]; }
@end

@interface UnwiredPushButtonManager : RCTViewManager
@end

@implementation UnwiredPushButtonManager
RCT_EXPORT_MODULE(UnwiredPushButton)
RCT_EXPORT_VIEW_PROPERTY(text, NSString)
RCT_EXPORT_VIEW_PROPERTY(label, NSString)
RCT_EXPORT_VIEW_PROPERTY(tint, NSColor)
RCT_EXPORT_VIEW_PROPERTY(textColor, NSColor)
RCT_EXPORT_VIEW_PROPERTY(focusColor, NSColor)
RCT_EXPORT_VIEW_PROPERTY(destructive, BOOL)
RCT_EXPORT_VIEW_PROPERTY(enabled, BOOL)
RCT_EXPORT_VIEW_PROPERTY(returnKey, BOOL)
RCT_EXPORT_VIEW_PROPERTY(escapeKey, BOOL)
RCT_EXPORT_VIEW_PROPERTY(backKey, BOOL)
RCT_EXPORT_VIEW_PROPERTY(symbol, NSString)
RCT_EXPORT_VIEW_PROPERTY(help, NSString)
RCT_EXPORT_VIEW_PROPERTY(onPress, RCTDirectEventBlock)
- (UnwiredPlatformView *)view { return [UnwiredPushButtonView new]; }
@end

@interface UnwiredPopUpButtonManager : RCTViewManager
@end

@implementation UnwiredPopUpButtonManager
RCT_EXPORT_MODULE(UnwiredPopUpButton)
RCT_EXPORT_VIEW_PROPERTY(sections, NSArray)
RCT_EXPORT_VIEW_PROPERTY(text, NSString)
RCT_EXPORT_VIEW_PROPERTY(symbol, NSString)
RCT_EXPORT_VIEW_PROPERTY(pullsDown, BOOL)
RCT_EXPORT_VIEW_PROPERTY(toolbar, BOOL)
RCT_EXPORT_VIEW_PROPERTY(borderless, BOOL)
RCT_EXPORT_VIEW_PROPERTY(label, NSString)
RCT_EXPORT_VIEW_PROPERTY(destructiveColor, NSColor)
RCT_EXPORT_VIEW_PROPERTY(enabled, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onSelect, RCTDirectEventBlock)
- (UnwiredPlatformView *)view { return [UnwiredPopUpButtonView new]; }
@end

@interface UnwiredSplitButtonManager : RCTViewManager
@end

@implementation UnwiredSplitButtonManager
RCT_EXPORT_MODULE(UnwiredSplitButton)
RCT_EXPORT_VIEW_PROPERTY(sections, NSArray)
RCT_EXPORT_VIEW_PROPERTY(text, NSString)
RCT_EXPORT_VIEW_PROPERTY(symbol, NSString)
RCT_EXPORT_VIEW_PROPERTY(menuText, NSString)
RCT_EXPORT_VIEW_PROPERTY(label, NSString)
RCT_EXPORT_VIEW_PROPERTY(menuLabel, NSString)
RCT_EXPORT_VIEW_PROPERTY(destructiveColor, NSColor)
RCT_EXPORT_VIEW_PROPERTY(enabled, BOOL)
RCT_EXPORT_VIEW_PROPERTY(onPress, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(onSelect, RCTDirectEventBlock)
- (UnwiredPlatformView *)view { return [UnwiredSplitButtonView new]; }
@end
#endif
