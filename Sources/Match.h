#import <Foundation/Foundation.h>
NSDictionary *ReadJSON(NSString *path);
NSArray<NSDictionary *> *Matches(NSString *draft, NSDictionary *rows, NSDictionary *prefs, NSDictionary *rules);
NSString *ShortName(NSString *identifier);
