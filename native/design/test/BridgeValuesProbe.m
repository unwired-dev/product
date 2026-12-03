#import "UnwiredBridgeValues.h"

// Prints how missing and malformed menu and alert values read, with NSNotFound as null.
int main(void)
{
  @autoreleasepool {
    id (^index)(id, NSUInteger) = ^id(id value, NSUInteger count) {
      NSInteger found = UnwiredBridgeIndex(value, count);
      return found == NSNotFound ? NSNull.null : @(found);
    };
    NSMutableArray *texts = [NSMutableArray arrayWithObject:UnwiredBridgeText(nil)];
    NSMutableArray *colors = [NSMutableArray arrayWithObject:@(UnwiredBridgeRGB(nil))];
    for (id value in @[NSNull.null, @5, @"", @"#", @"FF8000", @"#zz", @"#FF8000"]) {
      [texts addObject:UnwiredBridgeText(value)];
      [colors addObject:@(UnwiredBridgeRGB(value))];
    }
    NSMutableArray *indexes = [NSMutableArray arrayWithObject:index(nil, 2)];
    for (id value in @[NSNull.null, @"1", @-1, @0, @1, @2]) [indexes addObject:index(value, 2)];
    NSDictionary *result = @{@"texts": texts, @"colors": colors, @"indexes": indexes,
      @"noButtons": index(@0, 0)};
    NSData *data = [NSJSONSerialization dataWithJSONObject:result options:0 error:nil];
    [NSFileHandle.fileHandleWithStandardOutput writeData:data];
  }
  return 0;
}
