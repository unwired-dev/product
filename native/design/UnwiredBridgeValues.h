#import <Foundation/Foundation.h>

// Values JavaScript passes in menu items and alert questions, which can be missing, null or of
// another type. Each reads as a safe value, as Objective-C collection literals and AppKit and
// UIKit titles throw on nil (#3350).

// The string, or empty.
static inline NSString *UnwiredBridgeText(id value)
{
  return [value isKindOfClass:NSString.class] ? value : @"";
}

// The index if it is a number within `count`, otherwise NSNotFound.
static inline NSInteger UnwiredBridgeIndex(id value, NSUInteger count)
{
  if (![value isKindOfClass:NSNumber.class]) return NSNotFound;
  NSInteger index = [value integerValue];
  return index >= 0 && (NSUInteger)index < count ? index : NSNotFound;
}

// A `#RRGGBB` color's 0xRRGGBB, or black.
static inline unsigned int UnwiredBridgeRGB(id hex)
{
  unsigned int rgb = 0;
  NSString *text = UnwiredBridgeText(hex);
  if ([text hasPrefix:@"#"]) [[NSScanner scannerWithString:[text substringFromIndex:1]] scanHexInt:&rgb];
  return rgb;
}

// Whether RCTConvert can read a color without throwing: it reads an array's first three
// components, and an alpha after them, unchecked.
static inline BOOL UnwiredBridgeColorIsReadable(id value)
{
  if (![value isKindOfClass:NSArray.class]) return YES;
  if ([value count] < 3) return NO;
  for (id component in value) {
    if (![component isKindOfClass:NSNumber.class]) return NO;
  }
  return YES;
}
