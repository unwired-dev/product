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
    id (^observe)(void) = ^id {
      return [NSNotificationCenter.defaultCenter addObserverForName:name
                                                             object:storage
                                                              queue:NSOperationQueue.mainQueue
                                                         usingBlock:^(NSNotification *notification) {
                                                           if (NSThread.isMainThread) mainRuns++;
                                                           else otherRuns++;
                                                         }];
    };
    id observer = observe();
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

    // Posts from another thread, so a call is queued for the main queue, removes the observer, then
    // counts the calls the main queue runs before a marker queued after the removal.
    NSInteger (^runsAfterRemoval)(void (^)(void)) = ^NSInteger(void (^remove)(void)) {
      dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:name object:storage];
        dispatch_semaphore_signal(posted);
      });
      dispatch_semaphore_wait(posted, DISPATCH_TIME_FOREVER);
      remove();
      NSInteger removedRuns = mainRuns;
      __block BOOL drained = NO;
      dispatch_async(dispatch_get_main_queue(), ^{
        drained = YES;
      });
      NSDate *drainDeadline = [NSDate dateWithTimeIntervalSinceNow:3];
      while (!drained && [drainDeadline timeIntervalSinceNow] > 0) {
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
      }
      return drained ? mainRuns - removedRuns : -1;
    };
    NSInteger afterRemove = runsAfterRemoval(^{
      [NSNotificationCenter.defaultCenter removeObserver:observer];
    });
    // The three-argument form removes the token even with another name and object.
    id other = observe();
    NSInteger afterRemoveNamed = runsAfterRemoval(^{
      [NSNotificationCenter.defaultCenter removeObserver:other name:@"Other" object:NSNull.null];
    });

    NSDictionary *result = @{@"immediate" : @(immediate), @"waited" : @(waited), @"mainRuns" : @(mainRuns),
                             @"otherRuns" : @(otherRuns), @"runsAfterRemoval" : @[ @(afterRemove), @(afterRemoveNamed) ]};
    NSData *json = [NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingSortedKeys error:nil];
    printf("%s\n", [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
  }
  return 0;
}
