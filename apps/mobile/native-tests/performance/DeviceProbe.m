// Linked only into the two physical-device benchmark builds.
#import <UIKit/UIKit.h>
#import <mach/mach.h>
#import <objc/runtime.h>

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

static BOOL showsList(UIView *view) {
  if (view.hidden) return NO;
  // Only a filled message list is this tall. It needs no accessibility query to find.
  if ([view isKindOfClass:UIScrollView.class] && ((UIScrollView *)view).contentSize.height > 4000)
    return YES;
  for (UIView *child in view.subviews)
    if (showsList(child)) return YES;
  return NO;
}

@interface ListWatch : NSObject
@end
@implementation ListWatch
- (void)frame:(CADisplayLink *)link {
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (![scene isKindOfClass:UIWindowScene.class]) continue;
    for (UIWindow *window in ((UIWindowScene *)scene).windows)
      if (showsList(window)) {
        [link invalidate];
        record("list", now(), 0);
        return;
      }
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
    record("launch", now(), 0);
    ping();
    dispatch_async(dispatch_get_main_queue(), ^{
      UIApplication.sharedApplication.idleTimerDisabled = YES;
      [[CADisplayLink displayLinkWithTarget:[ListWatch new] selector:@selector(frame:)]
        addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    });

    Method send = class_getInstanceMethod(UIApplication.class, @selector(sendEvent:));
    void (*original)(UIApplication *, SEL, UIEvent *) = (void *)method_getImplementation(send);
    method_setImplementation(send, imp_implementationWithBlock(^(UIApplication *app, UIEvent *event) {
      if (event.type == UIEventTypeTouches && event.allTouches.anyObject.phase == UITouchPhaseEnded)
        record("touch", event.timestamp * 1000, 0);
      original(app, @selector(sendEvent:), event);
    }));
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification
      object:nil queue:nil usingBlock:^(NSNotification *note) { record("inactive", now(), 0); }];
  }
}
