#import <Cocoa/Cocoa.h>

@interface Palette : NSPanel <NSSearchFieldDelegate, NSWindowDelegate>
@property(copy) NSArray *inDraft;
@property(copy) void (^search)(NSString *query);
@property(copy) void (^accept)(NSArray *steps, BOOL hold);
@property(copy) void (^closed)(void);
- (void)openAt:(NSRect)anchor rows:(NSArray *)rows favorites:(NSArray *)stars recent:(NSArray *)recent note:(NSString *)note;
- (void)showPlan:(NSDictionary *)plan;
- (void)finish;
@end

@interface Capsule : NSPanel
@property(copy) void (^action)(void);
- (void)show:(NSString *)label anchor:(NSRect)anchor;
- (void)dismiss;
@end
BOOL Hovering(NSWindow *window);
