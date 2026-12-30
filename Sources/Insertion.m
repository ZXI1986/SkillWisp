#import "Insertion.h"
#import "Match.h"

static BOOL containsToken(NSString *body,NSDictionary *step){
    NSString *name=step[@"id"];
    for(NSString *token in [body componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]){
        if(![token hasPrefix:@"$"])continue;
        NSString *v=[token substringFromIndex:1].lowercaseString;
        if([v isEqual:name.lowercaseString]||(![step[@"ambiguous"] boolValue]&&[v isEqual:ShortName(name).lowercaseString]))return YES;
    }
    return NO;
}

NSDictionary *PlanInsertion(NSString *draft,NSString *quote,NSArray *steps,BOOL hold,NSDictionary *owned,BOOL toggle){
    if(![draft isKindOfClass:NSString.class]||draft.length>65536||!steps.count)return nil;
    NSString *prior=owned[@"prefix"];
    BOOL same=prior.length&&[draft hasPrefix:prior]&&[owned[@"echo"] isEqual:draft];
    if(!same)prior=@"";
    NSString *body=[draft substringFromIndex:prior.length];
    NSString *excerpt=@"";
    if(quote.length&&(!body.length||[body isEqual:@"\n"])){
        if(quote.length>4096||Sensitive(quote)||[quote containsString:@"\uFFFC"])return nil;
        excerpt=quote;
    }
    NSMutableArray *next=same?[owned[@"steps"] mutableCopy]:[NSMutableArray new];
    BOOL discussion=hold||(same&&[owned[@"hold"] boolValue]);
    NSMutableArray *added=[NSMutableArray new];
    for(NSDictionary *r in steps){
        NSString *key=r[@"id"];
        if(!key.length||[key rangeOfString:@"[^a-zA-Z0-9_.:+-]" options:NSRegularExpressionSearch].location!=NSNotFound)return nil;
        NSUInteger i=[[next valueForKey:@"id"] indexOfObject:key];
        if(i!=NSNotFound){
            if(toggle&&steps.count==1)[next removeObjectAtIndex:i];
        }else if(!containsToken(body,r)){
            [next addObject:r];[added addObject:key];
        }
    }
    if(next.count>16)return nil;
    NSString *prefix=Instruction(next,discussion);
    NSString *insert=[prefix stringByAppendingString:excerpt];
    if([insert isEqual:prior])return @{@"unchanged":@YES};
    NSString *echo=[insert stringByAppendingString:body];
    if(echo.length>65536)return nil;
    return @{@"replace":prior,@"insert":insert,@"prefix":prefix,@"echo":echo,
             @"steps":next,@"hold":@(discussion),@"added":added};
}

static id attribute(AXUIElementRef field,CFStringRef name){
    CFTypeRef ref=NULL;
    AXUIElementCopyAttributeValue(field,name,&ref);
    return CFBridgingRelease(ref);
}
BOOL ReadSelectionRange(id field,CFRange *r){
    id v=attribute((__bridge AXUIElementRef)field,kAXSelectedTextRangeAttribute);
    return v&&CFGetTypeID((__bridge CFTypeRef)v)==AXValueGetTypeID()&&
        AXValueGetValue((__bridge AXValueRef)v,kAXValueCFRangeType,r)&&r->location>=0&&r->length>=0;
}
static BOOL selectRange(AXUIElementRef f,CFRange range){
    id ref=CFBridgingRelease(AXValueCreate(kAXValueCFRangeType,&range));
    return AXUIElementSetAttributeValue(f,kAXSelectedTextRangeAttribute,(__bridge CFTypeRef)ref)==kAXErrorSuccess;
}
static BOOL postUnicodeChunk(pid_t pid, NSString *chunk) {
    if (!chunk.length || chunk.length > 20) return NO;
    UniChar units[20];
    [chunk getCharacters:units range:NSMakeRange(0, chunk.length)];
    CGEventRef down = CGEventCreateKeyboardEvent(NULL, 0, true);
    CGEventRef up = CGEventCreateKeyboardEvent(NULL, 0, false);
    if (!down || !up) {
        if (down) CFRelease(down);
        if (up) CFRelease(up);
        return NO;
    }
    CGEventSetFlags(down, 0);
    CGEventSetFlags(up, 0);
    CGEventKeyboardSetUnicodeString(down, chunk.length, units);
    CGEventKeyboardSetUnicodeString(up, chunk.length, units);
    CGEventPostToPid(pid, down);
    CGEventPostToPid(pid, up);
    CFRelease(down);
    CFRelease(up);
    return YES;
}
static BOOL postKey(pid_t pid, CGKeyCode code, CGEventFlags flags, NSString *unicode) {
    CGEventRef down = CGEventCreateKeyboardEvent(NULL, code, true);
    CGEventRef up = CGEventCreateKeyboardEvent(NULL, code, false);
    if (!down || !up) {
        if (down) CFRelease(down);
        if (up) CFRelease(up);
        return NO;
    }
    CGEventSetFlags(down, flags);
    CGEventSetFlags(up, flags);
    if (unicode.length && unicode.length <= 20) {
        UniChar units[20];
        [unicode getCharacters:units range:NSMakeRange(0, unicode.length)];
        CGEventKeyboardSetUnicodeString(down, unicode.length, units);
        CGEventKeyboardSetUnicodeString(up, unicode.length, units);
    }
    CGEventPostToPid(pid, down);
    CGEventPostToPid(pid, up);
    CFRelease(down);
    CFRelease(up);
    return YES;
}
static BOOL hasCompletionPopup(AXUIElementRef field) {
    id win = attribute(field, kAXWindowAttribute);
    if (!win) return NO;
    NSMutableArray *stack = [NSMutableArray arrayWithObject:win];
    for (int i = 0; stack.count && i < 600; i++) {
        id node = stack.lastObject;
        [stack removeLastObject];
        AXUIElementRef el = (__bridge AXUIElementRef)node;
        NSString *role = attribute(el, kAXRoleAttribute);
        if ([@[@"AXMenu", @"AXPopover"] containsObject:role]) return YES;
        NSString *sub = attribute(el, kAXSubroleAttribute);
        if ([sub isEqual:@"AXContentList"] || [sub isEqual:@"AXMenu"]) return YES;
        NSArray *cls = attribute(el, CFSTR("AXDOMClassList"));
        if ([cls isKindOfClass:NSArray.class]) {
            for (id c in cls) {
                if (![c isKindOfClass:NSString.class]) continue;
                NSString *low = [c lowercaseString];
                if ([low containsString:@"autocomplete"] || [low containsString:@"typeahead"] ||
                    [low containsString:@"slash-menu"] || [low containsString:@"mention"] ||
                    [low containsString:@"listbox"] || [low containsString:@"command-menu"]) {
                    return YES;
                }
            }
        }
        NSArray *kids = attribute(el, kAXChildrenAttribute);
        if ([kids isKindOfClass:NSArray.class] && kids.count) {
            [stack addObjectsFromArray:kids];
        }
    }
    return NO;
}
static BOOL postMoveToStart(pid_t pid) {
    // macOS 标准文首导航键：Cmd + UpArrow（keyCode 126），仅移动光标，绝不触发发送或修改文本
    return postKey(pid, 126, kCGEventFlagMaskCommand, nil);
}
BOOL ApplyInsertionChunks(id field, pid_t pid, NSDictionary *edit, BOOL (^stillValid)(void), NSString **outFailure) {
    AXUIElementRef f = (__bridge AXUIElementRef)field;
    NSString *insert = edit[@"insert"], *prior = edit[@"replace"];
    NSArray<NSString *> *chunks = edit[@"chunks"];
    CFRange original = {0, 0}, actual = {0, 0};
    pid_t owner = 0;
    if (!f || pid <= 0 || AXUIElementGetPid(f, &owner) != kAXErrorSuccess || owner != pid ||
        !insert || !prior || !stillValid()) {
        if (outFailure) *outFailure = @"目标句柄或进程校验未通过";
        return NO;
    }
    if ([insert rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) {
        NSString *old = attribute(f, kAXValueAttribute);
        if (prior.length || (![old isEqual:@""] && ![old isEqual:@"\n"]) ||
            ![edit[@"echo"] isEqual:[insert stringByAppendingString:old]] || !stillValid()) {
            if (outFailure) *outFailure = @"控制字符仅允许写入空白草稿";
            return NO;
        }
        BOOL ok = AXUIElementSetAttributeValue(f, kAXValueAttribute, (__bridge CFStringRef)insert) == kAXErrorSuccess;
        if (!ok && outFailure) *outFailure = @"AXValue 整框写入被拒";
        return ok;
    }

    BOOL canReadRange = ReadSelectionRange(field, &original);
    BOOL positioned = NO;

    // 路径 A：优先使用 AXSelectedTextRange 精确定位（支持替换已有前缀与追加）
    if (canReadRange && selectRange(f, CFRangeMake(0, prior.length))) {
        usleep(20000);
        if (stillValid() && ReadSelectionRange(field, &actual) &&
            actual.location == 0 && actual.length == prior.length &&
            (!prior.length || [prior isEqual:attribute(f, kAXSelectedTextAttribute)])) {
            positioned = YES;
        }
    }

    // 路径 B：兼容不支持写入 AXSelectedTextRange 的 Electron/Lexical/Webview 编辑器
    // 仅在首次向文首追加（prior.length == 0）时，发送 Cmd+Up 移到文首再核验光标位置
    if (!positioned && prior.length == 0 && insert.length > 0 && stillValid()) {
        if (postMoveToStart(pid)) {
            usleep(35000);
            if (!stillValid()) {
                if (outFailure) *outFailure = @"置顶期间焦点发生变化";
                return NO;
            }
            if (canReadRange) {
                if (ReadSelectionRange(field, &actual) && actual.location == 0 && actual.length == 0) {
                    positioned = YES;
                }
            } else {
                // 部分 Webview 不暴露 AXSelectedTextRange，但支持 Cmd+Up + Unicode 键入（后续仍会做 echo 回读核验）
                positioned = YES;
            }
        }
    }

    if (!positioned) {
        if (canReadRange && stillValid()) selectRange(f, original);
        if (outFailure) {
            *outFailure = [NSString stringWithFormat:@"光标置顶失败(read=%d prior=%lu loc=%ld len=%ld)",
                           canReadRange, (unsigned long)prior.length, (long)actual.location, (long)actual.length];
        }
        return NO;
    }

    if (!insert.length) {
        if (!prior.length || !stillValid()) {
            if (outFailure) *outFailure = @"无有效旧前缀可移除";
            return NO;
        }
        return postKey(pid, 51, 0, nil);
    }

    // 原生指令标签模式（单选技能且使用 / 或 $ 触发符）：
    // 先与正文留出分隔空格，再用真键码 + Unicode 发送触发符唤醒编辑器补全菜单，再键入技能名；
    // 仅当只读检测到补全弹窗出现时才发送安全的 Tab 键落定标签（严禁发送回车！）
    BOOL nativeTrigger = [edit[@"native_trigger_mode"] boolValue];
    NSString *sigil = edit[@"trigger_sigil"];
    NSString *skillName = edit[@"trigger_skill"];
    if (nativeTrigger && prior.length == 0 && sigil.length == 1 && skillName.length > 0) {
        NSString *currentVal = attribute(f, kAXValueAttribute);
        BOOL hasBody = [currentVal isKindOfClass:NSString.class] && currentVal.length > 0 && ![currentVal isEqual:@"\n"];
        if (hasBody) {
            if (!stillValid() || !postUnicodeChunk(pid, @" ")) {
                if (outFailure) *outFailure = @"预留分隔空格失败";
                return NO;
            }
            usleep(12000);
            // LeftArrow (123) 回到索引 0，使触发符和技能名位于空格之前
            if (!stillValid() || !postKey(pid, 123, 0, nil)) {
                if (outFailure) *outFailure = @"光标回退失败";
                return NO;
            }
            usleep(18000);
        }
        // 发送真实触发符键码（/ = 44, $ = 21 + Shift），同时绑定 Unicode 防止中文输入法打出顿号或人民币符号
        CGKeyCode sigilCode = [sigil isEqual:@"/"] ? 44 : 21;
        CGEventFlags sigilFlags = [sigil isEqual:@"$"] ? kCGEventFlagMaskShift : 0;
        if (!stillValid() || !postKey(pid, sigilCode, sigilFlags, sigil)) {
            if (outFailure) *outFailure = @"触发符发送失败";
            return NO;
        }
        usleep(45000);
        for (NSUInteger i = 0; i < skillName.length;) {
            NSRange r = [skillName rangeOfComposedCharacterSequencesForRange:NSMakeRange(i, MIN(8, skillName.length - i))];
            NSString *piece = [skillName substringWithRange:r];
            if (!stillValid() || !postUnicodeChunk(pid, piece)) {
                if (outFailure) *outFailure = @"技能名输入失败";
                return NO;
            }
            i = NSMaxRange(r);
            if (i < skillName.length) usleep(6000);
        }
        usleep(110000);
        // 仅在检测到补全弹窗且焦点仍在主输入框时发送安全 Tab（绝不发 Return，避免误发送）
        if (stillValid() && hasCompletionPopup(f)) {
            postKey(pid, 48, 0, nil);
        }
        return YES;
    }

    if (![chunks isKindOfClass:NSArray.class] || !chunks.count) {
        NSMutableArray *fallback = [NSMutableArray new];
        for (NSUInteger i = 0; i < insert.length;) {
            NSRange r = [insert rangeOfComposedCharacterSequencesForRange:NSMakeRange(i, MIN(16, insert.length - i))];
            [fallback addObject:[insert substringWithRange:r]];
            i = NSMaxRange(r);
        }
        chunks = fallback;
    }
    for (NSUInteger idx = 0; idx < chunks.count; idx++) {
        NSString *piece = chunks[idx];
        if (!stillValid()) {
            if (outFailure) *outFailure = @"分块写入中途焦点丢失";
            return NO;
        }
        if (!postUnicodeChunk(pid, piece)) {
            if (outFailure) *outFailure = @"Unicode 键入事件创建失败";
            return NO;
        }
        if (idx + 1 < chunks.count) usleep(4000);
    }
    return YES;
}
BOOL ApplyInsertion(id field,pid_t pid,NSDictionary *edit,BOOL (^stillValid)(void)){
    AXUIElementRef f=(__bridge AXUIElementRef)field;
    NSString *insert=edit[@"insert"],*prior=edit[@"replace"];
    CFRange original,actual;
    pid_t owner=0;
    if(!f||pid<=0||AXUIElementGetPid(f,&owner)!=kAXErrorSuccess||owner!=pid||
       !insert||!prior||!stillValid()||!ReadSelectionRange(field,&original))return NO;
    // Text-only events target the verified process. Never synthesize Return, paste or undo.
    if(insert.length>240||[insert rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound){
        // A long or multiline quotation is safe only in a verified empty composer.
        NSString *old=attribute(f,kAXValueAttribute);
        if(prior.length||(![old isEqual:@""]&&![old isEqual:@"\n"])||![edit[@"echo"] isEqual:[insert stringByAppendingString:old]]||!stillValid())return NO;
        return AXUIElementSetAttributeValue(f,kAXValueAttribute,(__bridge CFStringRef)insert)==kAXErrorSuccess;
    }
    if(!selectRange(f,CFRangeMake(0,prior.length)))return NO;
    if(!stillValid()||!ReadSelectionRange(field,&actual)||actual.location||actual.length!=prior.length||
       (prior.length&&![prior isEqual:attribute(f,kAXSelectedTextAttribute)])){
        if(stillValid())selectRange(f,original);
        return NO;
    }
    if(!insert.length){
        // Delete only a verified, generated selection. No empty-selection backspace.
        if(!prior.length||!stillValid())return NO;
    }
    UniChar units[240];
    [insert getCharacters:units range:NSMakeRange(0,insert.length)];
    CGEventRef down=CGEventCreateKeyboardEvent(NULL,insert.length?0:51,true);
    CGEventRef up=CGEventCreateKeyboardEvent(NULL,insert.length?0:51,false);
    BOOL ok=down&&up&&stillValid()&&ReadSelectionRange(field,&actual)&&!actual.location&&actual.length==prior.length;
    if(ok){
        CGEventSetFlags(down,0);CGEventSetFlags(up,0);
        if(insert.length){
            CGEventKeyboardSetUnicodeString(down,insert.length,units);
            CGEventKeyboardSetUnicodeString(up,insert.length,units);
        }
        CGEventPostToPid(pid,down);CGEventPostToPid(pid,up);
    }else if(stillValid())selectRange(f,original);
    if(down)CFRelease(down);
    if(up)CFRelease(up);
    return ok;
}
