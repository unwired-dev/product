#import <Foundation/Foundation.h>

// Edits a text storage from a background thread while the main thread waits for that edit, as
// React Native's text measurement and a main-thread layout do in #3239, then removes the observer
// while a call is still queued for the main queue (#3400).
int main(void)
{
  @autoreleasepool {
    NSString *name = @"NSTextStorageDidProcessEditingNotification";
    NSObject *storage = [NSObject new];
    __block NSInteger mainRuns = 0, otherRuns = 0;
    id observer = [NSNotificationCenter.defaultCenter addObserverForName:name
                                                               object:storage
                                                                queue:NSOperationQueue.mainQueue
                                                           usingBlock:^(NSNotification *notification) {
                                                             if (NSThread.isMainThread) mainRuns++;
                                                             else otherRuns++;
                                                           }];
    [NSNotificationCenter.defaultCenter postNotificationName:name object:storage];
    BOOL immediate = mainRuns == 1;

    dispatch_semaphore_t posted = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      [NSNotificationCenter.defaultCenter postNotificationName:name object:storage];
      dispatch_semaphore_signal(posted);
    });
    BOOL waited = dispatch_semaphore_wait(posted, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)) != 0;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
    while (mainRuns < 2 && [deadline timeIntervalSinceNow] > 0) {
      [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    if (waited) dispatch_semaphore_wait(posted, DISPATCH_TIME_FOREVER);

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      [NSNotificationCenter.defaultCenter postNotificationName:name object:storage];
      dispatch_semaphore_signal(posted);
    });
    dispatch_semaphore_wait(posted, DISPATCH_TIME_FOREVER);
    [NSNotificationCenter.defaultCenter removeObserver:observer];
    NSInteger removedRuns = mainRuns;
    // The main queue runs the queued call, if any, before this marker.
    __block BOOL drained = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
      drained = YES;
    });
    deadline = [NSDate dateWithTimeIntervalSinceNow:3];
    while (!drained && [deadline timeIntervalSinceNow] > 0) {
      [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    NSInteger runsAfterRemoval = drained ? mainRuns - removedRuns : -1;

    NSDictionary *result = @{@"immediate" : @(immediate), @"waited" : @(waited), @"mainRuns" : @(mainRuns),
                             @"otherRuns" : @(otherRuns), @"runsAfterRemoval" : @(runsAfterRemoval)};
    NSData *json = [NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingSortedKeys error:nil];
    printf("%s\n", [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
  }
  return 0;
}
