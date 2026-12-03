#import "UnwiredLanguagePreferences.h"
#import <dispatch/dispatch.h>

NSNotificationName const UnwiredLanguageDidChange = @"UnwiredLanguageDidChange";
static NSString *const preferenceKey = @"interfaceLanguage";

static id catalog(NSString *name)
{
  static NSMutableDictionary<NSString *, id> *catalogs;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ catalogs = [NSMutableDictionary new]; });
  @synchronized (catalogs) {
    id cached = catalogs[name];
    if (cached) return cached == NSNull.null ? nil : cached;
    NSURL *directory = [NSBundle.mainBundle URLForResource:@"catalogs" withExtension:@"bundle"];
    NSURL *url = [directory URLByAppendingPathComponent:[name stringByAppendingPathExtension:@"json"]];
    NSData *data = [NSData dataWithContentsOfURL:url];
    // A missing or unreadable catalog falls back to English instead of failing in Release.
    id parsed = data == nil ? nil : [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    catalogs[name] = parsed ?: NSNull.null;
    return parsed;
  }
}

// The chosen interface language, if it is still offered.
static NSString *preferredLanguage(void)
{
  NSString *preference = [NSUserDefaults.standardUserDefaults stringForKey:preferenceKey];
  return [[catalog(@"languages") valueForKey:@"code"] containsObject:preference] ? preference : nil;
}

// The chosen language, otherwise the best match for the system's languages.
static NSString *interfaceLanguage(NSString *preference)
{
  return preference ?: [NSBundle preferredLocalizationsFromArray:[catalog(@"languages") valueForKey:@"code"]
      forPreferences:NSLocale.preferredLanguages].firstObject ?: @"en";
}

NSDictionary *UnwiredLanguageSettings(void)
{
  NSString *preference = preferredLanguage();
  NSString *language = interfaceLanguage(preference);
  NSLocale *current = NSLocale.currentLocale;
  // A locale without a language, such as `_US`, takes the interface language's.
  NSString *languageCode = current.languageCode;
  NSMutableArray<NSString *> *components =
      [NSMutableArray arrayWithObject:languageCode.length > 0 ? languageCode : language];
  if (current.scriptCode) [components addObject:current.scriptCode];
  if (current.regionCode) [components addObject:current.regionCode];
  NSDictionary<NSString *, NSString *> *keywords =
      [NSLocale componentsFromLocaleIdentifier:current.localeIdentifier];
  NSMutableArray<NSString *> *extensions = [NSMutableArray array];
  NSString *calendar = keywords[@"calendar"];
  if (calendar) {
    NSDictionary *calendarAliases = @{@"gregorian": @"gregory", @"ethiopic-amete-alem": @"ethioaa"};
    [extensions addObject:@"ca"];
    [extensions addObject:calendarAliases[calendar] ?: calendar];
  }
  NSString *numbers = keywords[@"numbers"];
  if (numbers) {
    [extensions addObject:@"nu"];
    [extensions addObject:numbers];
  }
  // The locale identifier omits the user's 12/24-hour override.
  NSString *hourPattern = [NSDateFormatter dateFormatFromTemplate:@"j" options:0 locale:current];
  NSDictionary<NSString *, NSString *> *hourCycles =
      @{@"K": @"h11", @"h": @"h12", @"H": @"h23", @"k": @"h24"};
  BOOL quoted = NO;
  for (NSUInteger index = 0; index < hourPattern.length; index++) {
    NSString *symbol = [hourPattern substringWithRange:NSMakeRange(index, 1)];
    if ([symbol isEqualToString:@"'"]) quoted = !quoted;
    NSString *cycle = quoted ? nil : hourCycles[symbol];
    if (cycle) {
      [extensions addObject:@"hc"];
      [extensions addObject:cycle];
      break;
    }
  }
  if (extensions.count) {
    [components addObject:@"u"];
    [components addObjectsFromArray:extensions];
  }
  NSString *locale = preference ?: [components componentsJoinedByString:@"-"];
  // Foundation caches the system time zone until it is reset, so a change while running shows. Only
  // a settings read resets it: the reset is not thread-safe, and native text needs no time zone.
  [NSTimeZone resetSystemTimeZone];
  return @{@"preference": preference ?: NSNull.null, @"language": language, @"locale": locale,
      @"timeZone": NSTimeZone.systemTimeZone.name};
}

BOOL UnwiredSetLanguage(NSString *language)
{
  if (language && ![[catalog(@"languages") valueForKey:@"code"] containsObject:language]) return NO;
  if (language) {
    [NSUserDefaults.standardUserDefaults setObject:language forKey:preferenceKey];
  } else {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:preferenceKey];
  }
  [NSNotificationCenter.defaultCenter postNotificationName:UnwiredLanguageDidChange object:nil];
  return YES;
}

// A key missing from every catalog, or with no catalogs at all, reads as the key itself.
NSString *UnwiredNativeText(NSString *key)
{
  return catalog(interfaceLanguage(preferredLanguage()))[@"native"][key] ?: catalog(@"en")[@"native"][key] ?: key;
}
