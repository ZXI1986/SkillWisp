#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>

// Edits own only the prefix that this instance verified in the same composer.
NSDictionary *PlanInsertion(NSString *draft, NSString *quote, NSArray *steps, BOOL hold,
                            NSDictionary *owned, BOOL toggle);
BOOL ReadSelectionRange(id field, CFRange *range);
BOOL ApplyInsertion(id field, pid_t pid, NSDictionary *edit, BOOL (^stillValid)(void));
/// 执行 Rust Core 生成的安全分块写入计划（每块 ≤16 UTF-16 码元，兼容长前缀与非空草稿）。
/// outNote 在成功时可返回脱敏状态说明（如原生指令标签是否成功点击落定）。
BOOL ApplyInsertionChunks(id field, pid_t pid, NSDictionary *edit, BOOL (^stillValid)(void), NSString **outFailure, NSString **outNote);
