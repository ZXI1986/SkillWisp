#import <Cocoa/Cocoa.h>

@interface SkillLibrary : NSWindowController <NSSearchFieldDelegate>
@property(copy) void (^useSkills)(NSArray *rows);
@property(copy) void (^favorite)(NSString *identifier,BOOL saved);
@property(copy) void (^reloadCatalog)(void);
@property(copy) NSDictionary *data;
@property(copy) NSArray *diagnostics;
@property(copy) void (^command)(NSString *key,NSString *value);
@property(nonatomic,copy) NSString *activeHostFilter;
- (void)focusSearch;
@property(copy) NSString *connection;
@property(copy) NSString *watch;
@property(copy) NSArray *recent;
@property(copy) NSImage *brandIcon;
- (void)loadRows:(NSArray *)rows favorites:(NSArray *)stars;
- (void)displayPage:(NSString *)page;
- (void)showDetail:(NSDictionary *)row;
@end
NSImage *MenuMark(void);
