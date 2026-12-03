#import <stdlib.h>

#import "UnwiredLanguagePreferences.h"

static NSDictionary *snapshot(void)
{
  return @{@"settings": UnwiredLanguageSettings(),
    @"showInbox": UnwiredNativeText(@"showInbox"), @"hide": UnwiredNativeText(@"hide"),
    @"missing": UnwiredNativeText(@"missingKey")};
}

int main(int argc, const char *argv[])
{
  @autoreleasepool {
    NSArray *arguments = NSProcessInfo.processInfo.arguments;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *overrides = [[defaults volatileDomainForName:NSArgumentDomain] mutableCopy];
    for (NSString *key in @[@"AppleICUForce24HourTime", @"AppleICUForce12HourTime"]) {
      if (overrides[key]) overrides[key] = @([defaults boolForKey:key]);
    }
    [defaults setVolatileDomain:overrides forName:NSArgumentDomain];
    if ([arguments containsObject:@"--reset"]) {
      [NSUserDefaults.standardUserDefaults removePersistentDomainForName:NSBundle.mainBundle.bundleIdentifier];
    } else if ([arguments containsObject:@"--system"]) {
      UnwiredSetLanguage(nil);
    } else if ([arguments containsObject:@"--english"]) {
      UnwiredSetLanguage(@"en");
    }
    [NSUserDefaults.standardUserDefaults synchronize];
    id result = snapshot();
    if ([arguments containsObject:@"--switch-languages"]) {
      NSMutableArray *snapshots = [NSMutableArray new];
      for (id preference in @[NSNull.null, @"en", NSNull.null]) {
        UnwiredSetLanguage(preference == NSNull.null ? nil : preference);
        [snapshots addObject:snapshot()];
      }
      result = snapshots;
    }
    if ([arguments containsObject:@"--change-time-zone"]) {
      // The system time zone changes after a settings read; native text lookups leave it cached.
      setenv("TZ", "America/St_Johns", 1);
      for (int lookup = 0; lookup < 3; lookup++) UnwiredNativeText(@"showInbox");
      NSString *afterText = NSTimeZone.systemTimeZone.name;
      result = @{@"afterText": afterText, @"afterSettings": UnwiredLanguageSettings()[@"timeZone"]};
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:result options:0 error:nil];
    [NSFileHandle.fileHandleWithStandardOutput writeData:data];
  }
  return 0;
}
