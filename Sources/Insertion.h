#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>

// Edits own only the prefix that this instance verified in the same composer.
NSDictionary *PlanInsertion(NSString *draft, NSString *quote, NSArray *steps, BOOL hold,
                            NSDictionary *owned, BOOL toggle);
BOOL ReadSelectionRange(id field, CFRange *range);
BOOL ApplyInsertion(id field,pid_t pid,NSDictionary *edit,BOOL (^stillValid)(void));

