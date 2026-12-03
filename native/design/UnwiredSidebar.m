#import <React/RCTView.h>
#import <React/RCTViewManager.h>

#if TARGET_OS_OSX
#import <AppKit/AppKit.h>
#import <React/RCTSurfaceTouchHandler.h>

// The Inbox window's Mailboxes sidebar: an AppKit split-view sidebar item showing this view's
// React children, so AppKit collapses and expands it with its own animation. While mounted, the view
// adds the item to its window's split view, beside the Inbox; the view itself takes no space.
// React Native macOS 0.83.0 has no split view; remove this view when it offers one.
@interface UnwiredSidebarView : RCTView
@property (nonatomic) CGFloat thickness;
@property (nonatomic, copy) RCTDirectEventBlock onCollapse;
// Where the Inbox pane begins in the window, which AppKit moves on every frame of the sidebar's
// collapse and expand animation.
@property (nonatomic, copy) RCTDirectEventBlock onInset;
@end

static void *UnwiredSidebarCollapsed = &UnwiredSidebarCollapsed;

@implementation UnwiredSidebarView {
  NSViewController *_pane;
  // The pane is outside the React root view, so it delivers its own clicks to React.
  RCTSurfaceTouchHandler *_touchHandler;
  NSSplitViewItem *_item;
  __weak NSSplitViewController *_split;
  __weak NSView *_content;
  // The inset last reported, so repeated layout passes send nothing new.
  CGFloat _reportedInset;
}
- (instancetype)initWithFrame:(NSRect)frame
{
  if ((self = [super initWithFrame:frame])) {
    _reportedInset = -1;
    _pane = [NSViewController new];
    _pane.view = [RCTUIView new];
    _touchHandler = [RCTSurfaceTouchHandler new];
    [_touchHandler attachToView:_pane.view];
  }
  return self;
}
- (void)dealloc
{
  [self detach];
  [_touchHandler detachFromView:_pane.view];
}
- (void)didUpdateReactSubviews
{
  for (NSView *subview in self.reactSubviews) [_pane.view addSubview:subview];
}
- (void)viewDidMoveToWindow
{
  [super viewDidMoveToWindow];
  NSSplitViewController *split = (NSSplitViewController *)self.window.contentViewController;
  if (![split isKindOfClass:NSSplitViewController.class]) split = nil;
  if (split == _split && _item != nil) return;
  [self detach];
  if (split == nil) return;
  NSSplitViewItem *item = [NSSplitViewItem sidebarWithViewController:_pane];
  _item = item;
  _split = split;
  [self applyThickness];
  // A window at most 900pt wide starts without the sidebar, and narrowing a window to 900pt hides it:
  // beside the sidebar, the Inbox needs more than the rest of 900pt.
  item.collapsed = NSWidth(self.window.frame) <= 900;
  [item addObserver:self forKeyPath:@"collapsed" options:0 context:UnwiredSidebarCollapsed];
  [split insertSplitViewItem:item atIndex:0];
  NSView *content = split.splitViewItems.lastObject.viewController.view;
  content.postsFrameChangedNotifications = YES;
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reportInset)
      name:NSViewFrameDidChangeNotification object:content];
  _content = content;
  _pane.view.postsFrameChangedNotifications = YES;
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reportInset)
      name:NSViewFrameDidChangeNotification object:_pane.view];
  [self reportCollapse];
  [self reportInset];
}
- (void)detach
{
  _reportedInset = -1;
  if (_item == nil) return;
  [NSNotificationCenter.defaultCenter removeObserver:self name:NSViewFrameDidChangeNotification
      object:_content];
  [NSNotificationCenter.defaultCenter removeObserver:self name:NSViewFrameDidChangeNotification
      object:_pane.view];
  _content = nil;
  [_item removeObserver:self forKeyPath:@"collapsed" context:UnwiredSidebarCollapsed];
  [_split removeSplitViewItem:_item];
  _item = nil;
}
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change
                       context:(void *)context
{
  if (context != UnwiredSidebarCollapsed) {
    [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
    return;
  }
  [self reportCollapse];
}
- (void)setThickness:(CGFloat)thickness
{
  _thickness = thickness;
  [self applyThickness];
}
- (void)applyThickness
{
  if (_item == nil) return;
  _item.minimumThickness = _thickness;
  _item.maximumThickness = _thickness;
  _split.splitViewItems.lastObject.minimumThickness = 901 - _thickness;
}
- (void)reportCollapse
{
  if (self.onCollapse) self.onCollapse(@{@"collapsed": @(_item.collapsed)});
  [self reportInset];
}
// React Native can set the handler after the view joined its window; report the current inset then.
- (void)setOnInset:(RCTDirectEventBlock)onInset
{
  _onInset = [onInset copy];
  _reportedInset = -1;
  [self reportInset];
}
// The sidebar's visible width: its pane's trailing edge in the window, which AppKit moves through
// each frame of the collapse and expand animation, or zero once it is collapsed.
- (void)reportInset
{
  if (self.onInset == nil || _item == nil) return;
  NSView *pane = _pane.view;
  CGFloat edge = pane.window == nil || pane.isHiddenOrHasHiddenAncestor
      ? 0 : NSMaxX([pane convertRect:pane.bounds toView:nil]);
  CGFloat inset = MAX(0, edge);
  if (inset == _reportedInset) return;
  _reportedInset = inset;
  self.onInset(@{@"inset": @(inset)});
}
@end

@interface UnwiredSidebarManager : RCTViewManager
@end

@implementation UnwiredSidebarManager
RCT_EXPORT_MODULE(UnwiredSidebar)
RCT_EXPORT_VIEW_PROPERTY(thickness, CGFloat)
RCT_EXPORT_VIEW_PROPERTY(onCollapse, RCTDirectEventBlock)
RCT_EXPORT_VIEW_PROPERTY(onInset, RCTDirectEventBlock)
- (RCTView *)view { return [UnwiredSidebarView new]; }
@end

#endif
