#import <Cocoa/Cocoa.h>
@interface Catalog : NSObject
@property(nonatomic,copy) NSString *state;
@property(nonatomic,copy) void (^onUpdate)(BOOL success);
@property(nonatomic,copy) void (^onStatus)(NSString *);
@property(nonatomic,copy) void (^onCustomSync)(void (^done)(BOOL success));
@property(nonatomic,copy) NSString *script;
@property(nonatomic,copy) NSArray<NSString *> *roots;
@property(nonatomic,copy) NSURL *project;
@property(nonatomic,readonly) BOOL paused;
- (void)start;
- (void)stop;
- (void)refresh;
@end
NSDictionary *ProjectSkills(NSURL *folder);
