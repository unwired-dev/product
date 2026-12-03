#import <Foundation/Foundation.h>
#import <objc/runtime.h>

static NSNotificationName const UnwiredTextStorageEdited = @"NSTextStorageDidProcessEditingNotification";

// Marks an observer removed, so its calls still queued for the main queue are dropped.
@interface UnwiredTextStorageObserverRemoval : NSObject
@property (nonatomic, weak) id object;
@property (atomic) BOOL removed;
@end

@implementation UnwiredTextStorageObserverRemoval
@end

// UIKit's search field token counter observes its field's text storage on the main queue and never
// removes the observer (iOS 27). Once the field is freed, any text storage allocated at the same
// address matches it, and a post from another thread waits for the main queue. React Native
// measures text on its JavaScript thread while holding its text-measure lock, and the main thread
// takes that lock to lay out SwiftUI hosts, so the app froze for good (#3239). A text storage
// observer on the main queue therefore runs at once on the main thread, as before, and is queued
// there without waiting from any other thread. A queued call is dropped once its observer is
// removed, as a call the notification center queued itself would never run (#3400).
@implementation NSNotificationCenter (UnwiredTextStorageObservers)

+ (void)load
{
  SEL addSelector = @selector(addObserverForName:object:queue:usingBlock:);
  Method addMethod = class_getInstanceMethod(self, addSelector);
  typedef id (*Add)(id, SEL, NSNotificationName, id, NSOperationQueue *, void (^)(NSNotification *));
  Add add = (Add)method_getImplementation(addMethod);
  method_setImplementation(addMethod, imp_implementationWithBlock(^id(id center, NSNotificationName name, id object,
                                                                      NSOperationQueue *queue,
                                                                      void (^block)(NSNotification *)) {
    if (queue != NSOperationQueue.mainQueue || ![name isEqualToString:UnwiredTextStorageEdited]) {
      return add(center, addSelector, name, object, queue, block);
    }
    UnwiredTextStorageObserverRemoval *removal = [UnwiredTextStorageObserverRemoval new];
    removal.object = object;
    id observer = add(center, addSelector, name, object, nil, ^(NSNotification *notification) {
      if (NSThread.isMainThread) {
        block(notification);
      } else {
        dispatch_async(dispatch_get_main_queue(), ^{
          if (!removal.removed) block(notification);
        });
      }
    });
    objc_setAssociatedObject(observer, @selector(removeObserver:name:object:), removal,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return observer;
  }));

  // removeObserver: calls this with no name and no object.
  SEL removeSelector = @selector(removeObserver:name:object:);
  Method removeMethod = class_getInstanceMethod(self, removeSelector);
  typedef void (*Remove)(id, SEL, id, NSNotificationName, id);
  Remove remove = (Remove)method_getImplementation(removeMethod);
  method_setImplementation(removeMethod, imp_implementationWithBlock(^(id center, id observer,
                                                                       NSNotificationName name, id object) {
    UnwiredTextStorageObserverRemoval *removal = observer == nil ? nil : objc_getAssociatedObject(observer, removeSelector);
    if (removal != nil && (name == nil || [name isEqualToString:UnwiredTextStorageEdited]) &&
        (object == nil || object == removal.object)) {
      removal.removed = YES;
    }
    remove(center, removeSelector, observer, name, object);
  }));
}

@end
