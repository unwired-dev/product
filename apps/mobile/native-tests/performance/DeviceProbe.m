// Linked only into the two physical-device benchmark builds.
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <mach/mach.h>
#import <objc/runtime.h>
#import <sys/sysctl.h>
#import <sys/time.h>

static FILE *logFile;

static double now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }

static void record(const char *event, double start, double delay) {
  task_vm_info_data_t info = {};
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  kern_return_t result = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count);
  fprintf(logFile, "{\"event\":\"%s\",\"uptime\":%.3f,\"milliseconds\":%.3f,\"peak\":%lld}\n",
          event, start, delay, result == KERN_SUCCESS ? info.ledger_phys_footprint_peak : 0);
  fflush(logFile);
}

// Only one ping can be outstanding, including during synchronous startup.
static void ping(void) {
  double start = now();
  dispatch_async(dispatch_get_main_queue(), ^{
    double delay = now() - start;
    if (delay >= 100) record("stall", start, delay);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ ping(); });
  });
}

// The kernel starts the process some time before this file's constructor runs.
static double sinceProcessStart(void) {
  struct kinfo_proc info = {};
  size_t size = sizeof(info);
  int name[] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()};
  struct timeval wall;
  if (sysctl(name, 4, &info, &size, NULL, 0) || gettimeofday(&wall, NULL)) return -1;
  struct timeval start = info.kp_proc.p_starttime;
  return (wall.tv_sec - start.tv_sec) * 1e3 + (wall.tv_usec - start.tv_usec) / 1e3;
}

// Only a filled message list of the Swift app is this tall. It needs no accessibility query to find.
static double listHeight(UIView *view) {
  if (view.hidden) return 0;
  if ([view isKindOfClass:UIScrollView.class] && ((UIScrollView *)view).contentSize.height > 4000)
    return ((UIScrollView *)view).contentSize.height;
  for (UIView *child in view.subviews) {
    double height = listHeight(child);
    if (height) return height;
  }
  return 0;
}

@interface ListWatch : NSObject
@end
@implementation ListWatch
- (void)frame:(CADisplayLink *)link {
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (![scene isKindOfClass:UIWindowScene.class]) continue;
    for (UIWindow *window in ((UIWindowScene *)scene).windows) {
      double height = listHeight(window);
      if (!height) continue;
      [link invalidate];
      fprintf(logFile, "{\"event\":\"list\",\"uptime\":%.3f,\"height\":%.0f}\n", now(), height);
      fflush(logFile);
      return;
    }
  }
}
@end

@interface WKWebView (Presentation)
- (void)_doAfterNextPresentationUpdate:(void (^)(void))block;
@end

// The reader keeps a message one point tall until it has measured the text.
static BOOL showsText(WKWebView *view) {
  if (!view.window || view.bounds.size.height < 10) return NO;
  for (UIView *parent = view; parent; parent = parent.superview)
    if (parent.hidden || parent.alpha < 0.01) return NO;
  return YES;
}

static void webViews(UIView *view, NSMutableArray<WKWebView *> *found) {
  if ([view isKindOfClass:WKWebView.class]) {
    if (showsText((WKWebView *)view)) [found addObject:(WKWebView *)view];
    return;
  }
  for (UIView *child in view.subviews) webViews(child, found);
}

// Counts taps, so an answer from before a tap is not taken for its result.
static NSUInteger taps;

// Records what the app shows after a tap without an accessibility query.
@interface ShownWatch : NSObject
@end
@implementation ShownWatch {
  double lastHeight;
  BOOL heightChanged;
  NSUInteger tap;
  NSMapTable<WKWebView *, NSString *> *texts;
  NSHashTable<WKWebView *> *asking;
}
- (instancetype)init {
  self = [super init];
  texts = [NSMapTable weakToStrongObjectsMapTable];
  asking = [NSHashTable weakObjectsHashTable];
  return self;
}
- (void)frame:(CADisplayLink *)link {
  if (tap != taps) [texts removeAllObjects];
  tap = taps;
  double height = 0;
  NSMutableArray<WKWebView *> *views = [NSMutableArray new];
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (![scene isKindOfClass:UIWindowScene.class]) continue;
    for (UIWindow *window in ((UIWindowScene *)scene).windows) {
      height = height ?: listHeight(window);
      webViews(window, views);
    }
  }
  // The change, then the frame after it, once the list was handed over for drawing.
  BOOL changes = height != lastHeight;
  if (changes || heightChanged) {
    fprintf(logFile, "{\"event\":\"%s\",\"uptime\":%.3f,\"height\":%.0f}\n",
            changes ? "changed-list" : "shown-list", now(), height);
    fflush(logFile);
  }
  heightChanged = changes;
  lastHeight = height;
  for (WKWebView *view in views) {
    if ([asking containsObject:view]) continue;
    [asking addObject:view];
    NSUInteger asked = taps;
    [view evaluateJavaScript:@"document.body ? document.body.innerText : ''" inFrame:nil
              inContentWorld:WKContentWorld.defaultClientWorld completionHandler:^(id text, NSError *error) {
      [self->asking removeObject:view];
      if (asked != taps || !showsText(view)) return;
      NSRange end = [text isKindOfClass:NSString.class] ? [text rangeOfString:@" body."]
                                                        : NSMakeRange(NSNotFound, 0);
      if (end.location == NSNotFound) return;
      NSString *subject = [text substringToIndex:end.location];
      if ([subject isEqual:[self->texts objectForKey:view]]) return;
      [self->texts setObject:subject forKey:view];
      double found = now();
      [view _doAfterNextPresentationUpdate:^{
        if (asked != taps) return;
        if (!showsText(view)) {
          [self->texts removeObjectForKey:view];
          return;
        }
        fprintf(logFile, "{\"event\":\"shown-body\",\"uptime\":%.3f,\"found\":%.3f,\"subject\":\"%s\"}\n",
                now(), found, subject.UTF8String);
        fflush(logFile);
      }];
    }];
  }
}
@end

__attribute__((constructor)) static void startDeviceProbe(void) {
  @autoreleasepool {
    const char *mode = getenv("UNWIRED_LIFECYCLE_PATH");
    if (!mode || ![NSBundle.mainBundle.bundleIdentifier hasPrefix:@"dev.unwired.mock."]) return;
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/lifecycle.jsonl"];
    if (!strcmp(mode, "seed")) unlink(path.fileSystemRepresentation);
    logFile = fopen(path.fileSystemRepresentation, "a");
    if (!logFile) return;
    // The synthetic provider records body requests in the same file.
    setenv("UNWIRED_LIFECYCLE_PATH", path.fileSystemRepresentation, 1);
    record("launch", now(), sinceProcessStart());
    ping();
    // Queued behind any stall, so a launch without this event may have hung.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2500 * NSEC_PER_MSEC), dispatch_get_main_queue(),
                   ^{ record("settled", now(), 0); });
    dispatch_async(dispatch_get_main_queue(), ^{
      UIApplication.sharedApplication.idleTimerDisabled = YES;
      [[CADisplayLink displayLinkWithTarget:[ListWatch new] selector:@selector(frame:)]
        addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
      if (getenv("UNWIRED_RECORD_SHOWN"))
        [[CADisplayLink displayLinkWithTarget:[ShownWatch new] selector:@selector(frame:)]
          addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    });

    Method send = class_getInstanceMethod(UIApplication.class, @selector(sendEvent:));
    void (*original)(UIApplication *, SEL, UIEvent *) = (void *)method_getImplementation(send);
    method_setImplementation(send, imp_implementationWithBlock(^(UIApplication *app, UIEvent *event) {
      if (event.type == UIEventTypeTouches && event.allTouches.anyObject.phase == UITouchPhaseEnded) {
        record("touch", event.timestamp * 1000, 0);
        taps++;
      }
      original(app, @selector(sendEvent:), event);
    }));
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification
      object:nil queue:nil usingBlock:^(NSNotification *note) { record("inactive", now(), 0); }];
  }
}
