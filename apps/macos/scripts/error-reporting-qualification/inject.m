// Test-only library inserted into a disposable Mock Mail Session copy (never shipped).
// UNWIRED_QUALIFICATION_DIR names the run directory the mock signing lets the sandbox write.
// - Takes every URL Loading System request in the process and records it (requests.log).
// - Forwards the app's own Convex requests to the loopback receiver (UNWIRED_QUALIFICATION_PORT)
//   and fails every other request before it connects.
// - On <dir>/crash: injects sensitive values into the Sentry scope, then throws an uncaught
//   NSException carrying them from a background thread.
// - On <dir>/dump: writes the error-reporting Keychain state, credential redacted, to <dir>/state.json.
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *directory;
static NSString *port;

// One O_APPEND write per record keeps concurrent records whole; a lost record ends the run.
static void note(NSString *file, NSString *line) {
  NSData *data = [[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
  int fd = open([directory stringByAppendingPathComponent:file].fileSystemRepresentation,
                O_WRONLY | O_APPEND | O_CREAT, 0644);
  if (fd < 0 || write(fd, data.bytes, data.length) != (ssize_t)data.length) abort();
  close(fd);
}

@interface QualificationProtocol : NSURLProtocol
@property(nonatomic, strong) NSURLSessionDataTask *task;
@end

@implementation QualificationProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
  if ([NSURLProtocol propertyForKey:@"qualification" inRequest:request]) return NO;
  NSString *host = request.URL.host ?: @"";
  BOOL convex = [host hasSuffix:@".convex.site"] || [host hasSuffix:@".convex.cloud"];
  note(@"requests.log", [NSString stringWithFormat:@"%@ %@ %@ %@",
                                                   [NSDate date], request.HTTPMethod,
                                                   request.URL.absoluteString,
                                                   convex ? @"forwarded" : @"blocked"]);
  return YES;
}
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
  NSString *host = self.request.URL.host ?: @"";
  if (![host hasSuffix:@".convex.site"] && ![host hasSuffix:@".convex.cloud"]) {
    [self.client URLProtocol:self
            didFailWithError:[NSError errorWithDomain:NSURLErrorDomain
                                                 code:NSURLErrorNotConnectedToInternet
                                             userInfo:nil]];
    return;
  }
  NSMutableURLRequest *forward = [self.request mutableCopy];
  NSURLComponents *components = [NSURLComponents componentsWithURL:forward.URL
                                           resolvingAgainstBaseURL:NO];
  components.scheme = @"http";
  components.host = @"127.0.0.1";
  components.port = @(port.integerValue);
  forward.URL = components.URL;
  [NSURLProtocol setProperty:@YES forKey:@"qualification" inRequest:forward];
  NSURLSession *session = [NSURLSession
      sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]];
  __weak QualificationProtocol *weakSelf = self;
  self.task = [session dataTaskWithRequest:forward
                         completionHandler:^(NSData *data, NSURLResponse *response,
                                             NSError *error) {
                           QualificationProtocol *strong = weakSelf;
                           if (!strong) return;
                           if (error) {
                             [strong.client URLProtocol:strong didFailWithError:error];
                             return;
                           }
                           [strong.client URLProtocol:strong
                                   didReceiveResponse:response
                                   cacheStoragePolicy:NSURLCacheStorageNotAllowed];
                           [strong.client URLProtocol:strong didLoadData:data];
                           [strong.client URLProtocolDidFinishLoading:strong];
                         }];
  [self.task resume];
  [session finishTasksAndInvalidate];
}
- (void)stopLoading {
  note(@"requests.log", [NSString stringWithFormat:@"%@ cancelled %@", [NSDate date],
                                                   self.request.URL.absoluteString]);
  [self.task cancel];
}
@end

static id (*originalSession)(id, SEL, NSURLSessionConfiguration *, id, id);
static id qualificationSession(id cls, SEL selector, NSURLSessionConfiguration *configuration,
                               id delegate, id queue) {
  NSArray *classes = configuration.protocolClasses ?: @[];
  if (![classes containsObject:QualificationProtocol.class]) {
    configuration = [configuration copy];
    configuration.protocolClasses =
        [@[ QualificationProtocol.class ] arrayByAddingObjectsFromArray:classes];
  }
  return originalSession(cls, selector, configuration, delegate, queue);
}

static NSString *const email = @"alex@example.invalid";
static NSString *const messageId = @"<CAF4qualification.7d1e@mail.example.invalid>";
static NSString *const path = @"/Users/alex/Library/Mail/Draft-to-Rowan.eml";
static NSString *const sensitiveURL = @"https://mail.example.invalid/thread?q=garden&token=s3cr3t";
static NSString *const typed = @"Meet me at the boathouse at 7, bring the spare key";

static void raiseCrash(void) {
  Class sdk = NSClassFromString(@"_TtC6Sentry9SentrySDK");
  Class crumbClass = NSClassFromString(@"SentryBreadcrumb");
  NSMutableArray *applied = [NSMutableArray array];
  if (crumbClass && [sdk respondsToSelector:@selector(addBreadcrumb:)]) {
    id crumb = ((id(*)(id, SEL, NSUInteger, NSString *))objc_msgSend)(
        [crumbClass alloc], @selector(initWithLevel:category:), 3, @"mail");
    [crumb setValue:[NSString stringWithFormat:@"%@ %@ %@", email, messageId, typed]
             forKey:@"message"];
    [crumb setValue:@{@"path" : path, @"url" : sensitiveURL} forKey:@"data"];
    ((void (*)(id, SEL, id))objc_msgSend)(sdk, @selector(addBreadcrumb:), crumb);
    [applied addObject:@"breadcrumb"];
  }
  if ([sdk respondsToSelector:@selector(configureScope:)]) {
    void (^block)(id) = ^(id scope) {
      ((void (*)(id, SEL, id, id))objc_msgSend)(
          scope, @selector(setContextValue:forKey:),
          @{@"mailbox" : email, @"messageId" : messageId, @"file" : path, @"url" : sensitiveURL,
            @"typed" : typed},
          @"mail");
      ((void (*)(id, SEL, id, id))objc_msgSend)(scope, @selector(setExtraValue:forKey:), typed,
                                               @"typed");
      ((void (*)(id, SEL, id, id))objc_msgSend)(scope, @selector(setTagValue:forKey:), email,
                                               @"mailbox");
    };
    ((void (*)(id, SEL, id))objc_msgSend)(sdk, @selector(configureScope:), block);
    [applied addObject:@"scope"];
  }
  note(@"events.log", [NSString stringWithFormat:@"%@ crash sentry=%@ applied=%@", [NSDate date],
                                                 sdk ? @"loaded" : @"missing",
                                                 [applied componentsJoinedByString:@","]]);
  [NSThread detachNewThreadWithBlock:^{
    @throw [NSException
        exceptionWithName:NSInvalidArgumentException
                   reason:[NSString stringWithFormat:@"Could not send to %@ (%@) from %@ via %@: %@",
                                                     email, messageId, path, sensitiveURL, typed]
                 userInfo:@{@"mailbox" : email, @"file" : path, @"url" : sensitiveURL}];
  }];
}

static void dump(void) {
  NSString *service =
      [[NSBundle mainBundle].bundleIdentifier stringByAppendingString:@".error-reporting"];
  NSDictionary *query = @{
    (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
    (__bridge id)kSecAttrService : service,
    (__bridge id)kSecAttrAccount : @"installation",
    (__bridge id)kSecUseDataProtectionKeychain : @YES,
    (__bridge id)kSecReturnData : @YES,
    (__bridge id)kSecMatchLimit : (__bridge id)kSecMatchLimitOne,
  };
  CFTypeRef result = NULL;
  OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
  NSMutableDictionary *state = [NSMutableDictionary dictionary];
  if (status == errSecSuccess) {
    NSDictionary *value = [NSJSONSerialization JSONObjectWithData:(__bridge_transfer NSData *)result
                                                          options:0
                                                            error:nil];
    state = [value mutableCopy];
    state[@"credential"] = [NSString stringWithFormat:@"<redacted %lu>",
                                                      (unsigned long)[value[@"credential"] length]];
  }
  state[@"keychainStatus"] = @(status);
  NSString *collector = [[[[NSFileManager defaultManager]
      URLsForDirectory:NSApplicationSupportDirectory
             inDomains:NSUserDomainMask][0] URLByAppendingPathComponent:
      [NSBundle mainBundle].bundleIdentifier] URLByAppendingPathComponent:@"ErrorReporting"].path;
  state[@"errorReportingFiles"] =
      [[NSFileManager defaultManager] subpathsOfDirectoryAtPath:collector error:nil] ?: @[];
  NSData *data = [NSJSONSerialization dataWithJSONObject:state
                                                 options:NSJSONWritingPrettyPrinted |
                                                         NSJSONWritingSortedKeys
                                                   error:nil];
  [data writeToFile:[directory stringByAppendingPathComponent:@"state.json"] atomically:YES];
}

__attribute__((constructor)) static void install(void) {
  NSDictionary *environment = NSProcessInfo.processInfo.environment;
  directory = environment[@"UNWIRED_QUALIFICATION_DIR"];
  port = environment[@"UNWIRED_QUALIFICATION_PORT"];
  if (!directory || !port) return;
  Method method = class_getClassMethod(NSURLSession.class,
                                       @selector(sessionWithConfiguration:delegate:delegateQueue:));
  originalSession = (void *)method_setImplementation(method, (IMP)qualificationSession);
  [NSURLProtocol registerClass:QualificationProtocol.class];
  note(@"requests.log", @"");
  note(@"events.log", [NSString stringWithFormat:@"%@ launch pid=%d", [NSDate date],
                                                 NSProcessInfo.processInfo.processIdentifier]);
  dispatch_source_t timer =
      dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(0, 0));
  dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 4, NSEC_PER_SEC / 20);
  dispatch_source_set_event_handler(timer, ^{
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *crashTrigger = [directory stringByAppendingPathComponent:@"crash"];
    NSString *dumpTrigger = [directory stringByAppendingPathComponent:@"dump"];
    if ([files removeItemAtPath:dumpTrigger error:nil]) dump();
    if ([files removeItemAtPath:crashTrigger error:nil]) raiseCrash();
  });
  dispatch_resume(timer);
  objc_setAssociatedObject(NSProcessInfo.processInfo, "qualification-timer", timer,
                           OBJC_ASSOCIATION_RETAIN);
}
