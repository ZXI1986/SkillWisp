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
    // Never dispatch Return, keypad Enter, or Tab to the host.
    if (code == 36 || code == 76 || code == 48) return NO;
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
static BOOL supportsPress(AXUIElementRef el) {
    CFArrayRef actions = NULL;
    if (AXUIElementCopyActionNames(el, &actions) != kAXErrorSuccess || !actions) return NO;
    BOOL ok = [(__bridge NSArray *)actions containsObject:(__bridge NSString *)kAXPressAction];
    CFRelease(actions);
    return ok;
}
static BOOL isDescendant(id node, id ancestor) {
    id cur = node;
    for (int d = 0; d < 12 && cur; d++, cur = attribute((__bridge AXUIElementRef)cur, kAXParentAttribute)) {
        if ([cur isEqual:ancestor]) return YES;
    }
    return NO;
}
static BOOL textMatchesSkill(NSString *raw, NSString *sigil, NSString *skillName) {
    if (![raw isKindOfClass:NSString.class] || !raw.length) return NO;
    NSString *t = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    NSString *sn = skillName.lowercaseString;
    NSString *withSigil = [sigil stringByAppendingString:sn];
    if ([t isEqual:sn] || [t isEqual:withSigil]) return YES;
    // 部分菜单项的 title 会拼上简短描述（如 "/impeccable  界面美学..."），匹配首词
    NSArray *parts = [t componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *first = parts.firstObject;
    return [first isEqual:sn] || [first isEqual:withSigil];
}
static NSRect elementRect(AXUIElementRef el) {
    id p = attribute(el, kAXPositionAttribute), s = attribute(el, kAXSizeAttribute);
    CGPoint pt = {0}; CGSize sz = {0};
    if (!p || !s) return NSZeroRect;
    AXValueGetValue((__bridge AXValueRef)p, kAXValueCGPointType, &pt);
    AXValueGetValue((__bridge AXValueRef)s, kAXValueCGSizeType, &sz);
    return (NSRect){pt, sz};
}
static BOOL composing(AXUIElementRef field) {
    id value=attribute(field,CFSTR("AXMarkedTextRange"));
    CFRange range;
    return value && CFGetTypeID((__bridge CFTypeRef)value)==AXValueGetTypeID() &&
        AXValueGetValue((__bridge AXValueRef)value,kAXValueCFRangeType,&range) && range.length>0;
}

// Only the matching item itself may receive AXPress. Never infer a button
// from nearby text, a sibling, or a translated title.
static BOOL matchesItem(AXUIElementRef item, id window, NSString *sigil, NSString *name) {
    NSString *role=attribute(item,kAXRoleAttribute);
    if (!([role isEqual:@"AXMenuItem"] || [role isEqual:@"AXListItem"] || [role isEqual:@"AXRow"])) return NO;
    if (![window isEqual:attribute(item,kAXWindowAttribute)] ||
        ![attribute(item,kAXEnabledAttribute) boolValue]) return NO;
    id parent=attribute(item,kAXParentAttribute);
    NSString *container=parent?attribute((__bridge AXUIElementRef)parent,kAXRoleAttribute):nil;
    if (!([container isEqual:@"AXMenu"] || [container isEqual:@"AXList"])) return NO;
    return (textMatchesSkill(attribute(item,kAXTitleAttribute),sigil,name) ||
            textMatchesSkill(attribute(item,kAXValueAttribute),sigil,name)) && supportsPress(item);
}

static int confirmCompletionChip(AXUIElementRef field, pid_t pid, NSString *sigil, NSString *name,
                                 BOOL (^valid)(void)) {
    NSString *token=[sigil stringByAppendingString:name];
    BOOL (^ready)(void)=^BOOL{
        CFRange sel;
        NSString *value=attribute(field,kAXValueAttribute);
        return valid() && !composing(field) && [value isKindOfClass:NSString.class] &&
            ([value isEqual:token] || [value hasPrefix:[token stringByAppendingString:@" "]]) &&
            ReadSelectionRange((__bridge id)field,&sel) && !sel.length && sel.location==(CFIndex)token.length;
    };
    if (!ready()) return 0;
    id window=attribute(field,kAXWindowAttribute);
    NSRect rect=elementRect(field);
    if (!window || NSIsEmptyRect(rect)) return 0;
    AXUIElementRef app=AXUIElementCreateApplication(pid);
    if (!app) return 0;
    AXUIElementSetMessagingTimeout(app,0.08);
    id match=nil;
    for (int i=0;i<12 && !match;i++){
        float x=rect.origin.x+(i%2?MIN(180,rect.size.width*.45):MIN(85,rect.size.width*.2));
        float y=rect.origin.y-24-(i/2)*17;
        AXUIElementRef hit=NULL;
        if(y<10 || AXUIElementCopyElementAtPosition(app,x,y,&hit)!=kAXErrorSuccess || !hit)continue;
        id node=CFBridgingRelease(hit);
        if (isDescendant(node,(__bridge id)field)) continue;
        for(int j=0;node && j<4;j++){
            AXUIElementRef el=(__bridge AXUIElementRef)node;
            if(matchesItem(el,window,sigil,name)){match=node;break;}
            if(supportsPress(el))break;
            node=attribute(el,kAXParentAttribute);
        }
    }
    CFRelease(app);
    if(!match)return 0;
    AXUIElementRef item=(__bridge AXUIElementRef)match;
    if(!matchesItem(item,window,sigil,name) || !ready())return 0;
    return AXUIElementPerformAction(item,kAXPressAction)==kAXErrorSuccess?2:1;
}
static BOOL postMoveToStart(pid_t pid) {
    // macOS 标准文首导航键：Cmd + UpArrow（keyCode 126），仅移动光标，绝不触发发送或修改文本
    return postKey(pid, 126, kCGEventFlagMaskCommand, nil);
}
BOOL ApplyInsertionChunks(id field, pid_t pid, NSDictionary *edit, BOOL (^stillValid)(void), BOOL (^windowStillValid)(void), NSString **outFailure, NSString **outNote) {

    AXUIElementRef f = (__bridge AXUIElementRef)field;
    BOOL (^safe)(void)=^BOOL{
        return stillValid() && (!windowStillValid || windowStillValid()) && !composing(f);
    };
    NSString *insert = edit[@"insert"], *prior = edit[@"replace"];
    NSArray<NSString *> *chunks = edit[@"chunks"];
    CFRange original = {0, 0}, actual = {0, 0};
    pid_t owner = 0;
    if (!f || pid <= 0 || AXUIElementGetPid(f, &owner) != kAXErrorSuccess || owner != pid ||
        !insert || !prior || !safe()) {
        if (outFailure) *outFailure = @"目标句柄或进程校验未通过";
        return NO;
    }
    if ([insert rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) {
        NSString *old = attribute(f, kAXValueAttribute);
        if (prior.length || (![old isEqual:@""] && ![old isEqual:@"\n"]) ||
            ![edit[@"echo"] isEqual:[insert stringByAppendingString:old]] || !safe()) {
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
        if (safe() && ReadSelectionRange(field, &actual) &&
            actual.location == 0 && actual.length == prior.length &&
            (!prior.length || [prior isEqual:attribute(f, kAXSelectedTextAttribute)])) {
            positioned = YES;
        }
    }

    // 路径 B：兼容不支持写入 AXSelectedTextRange 的 Electron/Lexical/Webview 编辑器
    // 仅在首次向文首追加（prior.length == 0）时，发送 Cmd+Up 移到文首再核验光标位置
    if (!positioned && prior.length == 0 && insert.length > 0 && safe()) {
        if (canReadRange && postMoveToStart(pid)) {
            usleep(35000);
            if (!safe()) {
                if (outFailure) *outFailure = @"置顶期间焦点发生变化";
                return NO;
            }
            positioned=ReadSelectionRange(field,&actual) && actual.location==0 && actual.length==0;
        }
    }

    if (!positioned) {
        if (canReadRange && safe()) selectRange(f, original);
        if (outFailure) {
            *outFailure = [NSString stringWithFormat:@"光标置顶失败(read=%d prior=%lu loc=%ld len=%ld)",
                           canReadRange, (unsigned long)prior.length, (long)actual.location, (long)actual.length];
        }
        return NO;
    }

    if (!insert.length) {
        if (!prior.length || !safe()) {
            if (outFailure) *outFailure = @"无有效旧前缀可移除";
            return NO;
        }
        return postKey(pid, 51, 0, nil);
    }

    // A popup can take focus after the very first character. Deliver a short
    // token (and any needed separator) together, without a follow-up keystroke.
    NSString *sigil = edit[@"trigger_sigil"], *skillName = edit[@"trigger_skill"];
    if ([edit[@"native_trigger_mode"] boolValue] && !prior.length &&
        ([sigil isEqual:@"$"] || [sigil isEqual:@"/"]) && skillName.length) {
        NSString *token=[sigil stringByAppendingString:skillName];
        NSString *body=attribute(f,kAXValueAttribute);
        if (![body isKindOfClass:NSString.class] ||
            (![insert isEqual:token] && ![insert isEqual:[token stringByAppendingString:@" "]])) return NO;
        NSString *payload=(!body.length || [body isEqual:@"\n"])?token:insert;
        if (payload.length<=16) {
            if (!safe() || !postUnicodeChunk(pid,payload)) {
                if(outFailure)*outFailure=@"输入框已变更或无法写入";
                return NO;
            }
            usleep(160000);
            int result=confirmCompletionChip(f,pid,sigil,skillName,safe);
            if(outNote)*outNote=result==2?@"已请求客户端选择候选项":@"请手动确认技能候选项";
            return YES;
        }
        // Longer commands use the guarded chunk writer below.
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
        if (![piece isKindOfClass:NSString.class] || [piece rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound || !safe()) {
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
