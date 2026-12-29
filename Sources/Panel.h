#import <Cocoa/Cocoa.h>
@interface SuggestionPanel : NSPanel
@property(copy) void (^choose)(NSInteger index);
- (void)present:(NSArray *)rows anchor:(NSRect)axRect shortcuts:(BOOL)keys;
- (void)follow:(NSRect)axRect;
- (void)dismiss:(BOOL)immediate;
@end
