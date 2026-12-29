#import <Foundation/Foundation.h>
NSDictionary *ReadJSON(NSString *path);
NSArray<NSDictionary *> *Matches(NSString *draft, NSDictionary *rows, NSDictionary *prefs, NSDictionary *rules);
NSString *ShortName(NSString *identifier);
// All context is scoped to the focused composer. Only IDs are kept between turns.
NSDictionary *Recommend(NSString *draft, NSDictionary *rows, NSDictionary *prefs, NSDictionary *rules, NSDictionary *context);
NSDictionary *ProjectHints(NSURL *directory);
NSString *Instruction(NSArray *steps, BOOL discuss);
NSArray *AllowedSkills(NSDictionary *rows, NSDictionary *prefs);
NSArray *ReadFlows(NSString *path);
BOOL Sensitive(NSString *s);
NSString *Reason(NSDictionary *r);
