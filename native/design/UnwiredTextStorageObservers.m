#import <Foundation/Foundation.h>
#import <objc/runtime.h>

// UIKit's search field token counter observes its field's text storage on the main queue and never
// removes the observer (iOS 27). Once the field is freed, any text storage allocated at the same
// address matches it, and a post from another thread waits for the main queue. React Native
// measures text on its JavaScript thread while holding its text-measure lock, and the main thread
// takes that lock to lay out SwiftUI hosts, so the app froze for good (#3239). A text storage
// observer on the main queue therefore runs at once on the main thread, as before, and is queued
// there without waiting from any other thread.
@implementation NSNotificationCenter (UnwiredTextStorageObservers)

+ (void)load
{
  SEL selector = @selector(addObserverForName:object:queue:usingBlock:);
  Method method = class_getInstanceMethod(self, selector);
  typedef id (*Add)(id, SEL, NSNotificationName, id, NSOperationQueue *, void (^)(NSNotification *));
  Add add = (Add)method_getImplementation(method);
  method_setImplementation(method, imp_implementationWithBlock(^id(id center, NSNotificationName name, id object,
                                                                   NSOperationQueue *queue,
                                                                   void (^block)(NSNotification *)) {
    if (queue != NSOperationQueue.mainQueue || ![name isEqualToString:@"NSTextStorageDidProcessEditingNotification"]) {
      return add(center, selector, name, object, queue, block);
    }
    return add(center, selector, name, object, nil, ^(NSNotification *notification) {
      if (NSThread.isMainThread) {
        block(notification);
      } else {
        dispatch_async(dispatch_get_main_queue(), ^{
          block(notification);
        });
      }
    });
  }));
}

@end
