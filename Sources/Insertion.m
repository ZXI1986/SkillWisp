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
static CGKeyCode asciiKeyCode(unichar ch, CGEventFlags *outFlags) {
    if (outFlags) *outFlags = 0;
    switch (ch) {
        case 'a': case 'A': if (ch=='A' && outFlags) *outFlags = kCGEventFlagMaskShift; return 0;
        case 's': case 'S': if (ch=='S' && outFlags) *outFlags = kCGEventFlagMaskShift; return 1;
        case 'd': case 'D': if (ch=='D' && outFlags) *outFlags = kCGEventFlagMaskShift; return 2;
        case 'f': case 'F': if (ch=='F' && outFlags) *outFlags = kCGEventFlagMaskShift; return 3;
        case 'h': case 'H': if (ch=='H' && outFlags) *outFlags = kCGEventFlagMaskShift; return 4;
        case 'g': case 'G': if (ch=='G' && outFlags) *outFlags = kCGEventFlagMaskShift; return 5;
        case 'z': case 'Z': if (ch=='Z' && outFlags) *outFlags = kCGEventFlagMaskShift; return 6;
        case 'x': case 'X': if (ch=='X' && outFlags) *outFlags = kCGEventFlagMaskShift; return 7;
        case 'c': case 'C': if (ch=='C' && outFlags) *outFlags = kCGEventFlagMaskShift; return 8;
        case 'v': case 'V': if (ch=='V' && outFlags) *outFlags = kCGEventFlagMaskShift; return 9;
        case 'b': case 'B': if (ch=='B' && outFlags) *outFlags = kCGEventFlagMaskShift; return 11;
        case 'q': case 'Q': if (ch=='Q' && outFlags) *outFlags = kCGEventFlagMaskShift; return 12;
        case 'w': case 'W': if (ch=='W' && outFlags) *outFlags = kCGEventFlagMaskShift; return 13;
        case 'e': case 'E': if (ch=='E' && outFlags) *outFlags = kCGEventFlagMaskShift; return 14;
        case 'r': case 'R': if (ch=='R' && outFlags) *outFlags = kCGEventFlagMaskShift; return 15;
        case 'y': case 'Y': if (ch=='Y' && outFlags) *outFlags = kCGEventFlagMaskShift; return 16;
        case 't': case 'T': if (ch=='T' && outFlags) *outFlags = kCGEventFlagMaskShift; return 17;
        case '1': return 18; case '2': return 19; case '3': return 20; case '4': return 21;
        case '6': return 22; case '5': return 23; case '9': return 25; case '7': return 26;
        case '-': return 27;
        case '_': if (outFlags) *outFlags = kCGEventFlagMaskShift; return 27;
        case '8': return 28; case '0': return 29;
        case 'o': case 'O': if (ch=='O' && outFlags) *outFlags = kCGEventFlagMaskShift; return 31;
        case 'u': case 'U': if (ch=='U' && outFlags) *outFlags = kCGEventFlagMaskShift; return 32;
        case 'i': case 'I': if (ch=='I' && outFlags) *outFlags = kCGEventFlagMaskShift; return 34;
        case 'p': case 'P': if (ch=='P' && outFlags) *outFlags = kCGEventFlagMaskShift; return 35;
        case 'l': case 'L': if (ch=='L' && outFlags) *outFlags = kCGEventFlagMaskShift; return 37;
        case 'j': case 'J': if (ch=='J' && outFlags) *outFlags = kCGEventFlagMaskShift; return 38;
        case 'k': case 'K': if (ch=='K' && outFlags) *outFlags = kCGEventFlagMaskShift; return 40;
        case 'n': case 'N': if (ch=='N' && outFlags) *outFlags = kCGEventFlagMaskShift; return 45;
        case 'm': case 'M': if (ch=='M' && outFlags) *outFlags = kCGEventFlagMaskShift; return 46;
        case '.': return 47;
        case '/': return 44;
        case '$': if (outFlags) *outFlags = kCGEventFlagMaskShift; return 21;
        case ':': if (outFlags) *outFlags = kCGEventFlagMaskShift; return 41;
        default: return 0;
    }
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
static BOOL clickScreenPoint(NSRect axBox) {
    if (NSIsEmptyRect(axBox) || axBox.size.width < 10 || axBox.size.height < 10) return NO;
    CGPoint pt = CGPointMake(axBox.origin.x + MIN(48.0, axBox.size.width * 0.25),
                             axBox.origin.y + axBox.size.height * 0.5);
    CGEventRef down = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseDown, pt, kCGMouseButtonLeft);
    CGEventRef up = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseUp, pt, kCGMouseButtonLeft);
    if (!down || !up) {
        if (down) CFRelease(down);
        if (up) CFRelease(up);
        return NO;
    }
    CGEventPost(kCGHIDEventTap, down);
    usleep(18000);
    CGEventPost(kCGHIDEventTap, up);
    CFRelease(down);
    CFRelease(up);
    return YES;
}
static BOOL textMatchesSkillOrTitle(NSString *raw, NSString *sigil, NSString *skillName, NSString *skillTitle) {
    if (textMatchesSkill(raw, sigil, skillName)) return YES;
    if (![raw isKindOfClass:NSString.class] || !skillTitle.length) return NO;
    NSString *t = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    NSString *tl = skillTitle.lowercaseString;
    return [t isEqual:tl] || [t hasPrefix:[tl stringByAppendingString:@" "]];
}
/// 通过 O(1) 坐标命中探测主输入框正上方弹出的补全菜单（不受长对话历史节点数影响），
/// 校验命中文本精确匹配目标技能后，执行 AXPressAction 或精准点击落定为原生胶囊。
/// 严禁盲发 Tab 或 Return，避免把 Codex 焦点踢出输入框导致补全列表瞬间闪没。
static int clickCompletionByHitTest(AXUIElementRef field, pid_t pid, NSString *sigil, NSString *skillName, NSString *skillTitle, BOOL (^isCollapsed)(void)) {
    NSRect fr = elementRect(field);
    if (NSIsEmptyRect(fr)) return 0;
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    if (!app) return 0;
    AXUIElementSetMessagingTimeout(app, 0.15);
    id fieldObj = (__bridge id)field;

    // 采样覆盖 Antigravity（dy=24..64）与带「此计算机|选择项目」顶条的 Codex（dy=62..108）
    CGFloat dyList[5] = {26.0, 46.0, 66.0, 86.0, 106.0};
    CGFloat dxList[2] = {MIN(85.0, fr.size.width * 0.2), MIN(180.0, fr.size.width * 0.45)};
    int found = 0;

    for (int yi = 0; yi < 5 && found < 2; yi++) {
        for (int xi = 0; xi < 2 && found < 2; xi++) {
            float sx = (float)(fr.origin.x + dxList[xi]);
            float sy = (float)(fr.origin.y - dyList[yi]);
            if (sy < 10.0f) continue;
            AXUIElementRef hit = NULL;
            if (AXUIElementCopyElementAtPosition(app, sx, sy, &hit) != kAXErrorSuccess || !hit) continue;
            id hitObj = CFBridgingRelease(hit);
            if ([hitObj isEqual:fieldObj] || isDescendant(hitObj, fieldObj)) continue;

            // 沿命中节点向上最多检查 5 层，确认该浮层项文本精确匹配目标技能名或标题
            id matchedNode = nil;
            id pressable = nil;
            id cur = hitObj;
            for (int up = 0; up < 5 && cur; up++, cur = attribute((__bridge AXUIElementRef)cur, kAXParentAttribute)) {
                AXUIElementRef cel = (__bridge AXUIElementRef)cur;
                if (!pressable && supportsPress(cel)) pressable = cur;
                if (!matchedNode) {
                    CFStringRef attrs[3] = {kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute};
                    for (int a = 0; a < 3; a++) {
                        id v = attribute(cel, attrs[a]);
                        if ([v isKindOfClass:NSString.class] && textMatchesSkillOrTitle(v, sigil, skillName, skillTitle)) {
                            matchedNode = cur;
                            break;
                        }
                    }
                    if (!matchedNode) {
                        NSArray *kids = attribute(cel, kAXChildrenAttribute);
                        if ([kids isKindOfClass:NSArray.class] && kids.count <= 10) {
                            for (id k in kids) {
                                id kv = attribute((__bridge AXUIElementRef)k, kAXValueAttribute) ?: attribute((__bridge AXUIElementRef)k, kAXTitleAttribute);
                                if ([kv isKindOfClass:NSString.class] && textMatchesSkillOrTitle(kv, sigil, skillName, skillTitle)) {
                                    matchedNode = cur;
                                    break;
                                }
                            }
                        }
                    }
                }
                if (matchedNode && pressable) break;
            }

            if (matchedNode) {
                found = 1;
                if (pressable && AXUIElementPerformAction((__bridge AXUIElementRef)pressable, kAXPressAction) == kAXErrorSuccess) {
                    usleep(75000);
                    if (isCollapsed()) { found = 2; break; }
                }
                NSRect clickBox = elementRect((__bridge AXUIElementRef)(pressable ?: matchedNode));
                if (NSIsEmptyRect(clickBox)) clickBox = NSMakeRect(sx - 12, sy - 10, 40, 20);
                if (clickScreenPoint(clickBox)) {
                    usleep(85000);
                    if (isCollapsed()) { found = 2; break; }
                }
            }
        }
    }
    CFRelease(app);
    return found;
}
/// 在宿主窗口的补全弹窗中查找匹配目标技能的候选项，并通过 AXPressAction / 精准点击落定为原生胶囊。
/// 返回值：2=已点击落定，1=找到弹窗项但未折叠（保持弹窗停留供用户确认），0=未发现匹配弹窗项。
static int clickCompletionItem(AXUIElementRef field, pid_t pid, NSString *sigil, NSString *skillName, NSString *skillTitle, NSString *beforeTriggerValue) {
    NSString *rawToken = [sigil stringByAppendingString:skillName].lowercaseString;
    BOOL (^isCollapsed)(void) = ^BOOL {
        NSString *nowVal = attribute(field, kAXValueAttribute);
        if (![nowVal isKindOfClass:NSString.class]) return NO;
        if ([nowVal containsString:@"\uFFFC"]) return YES;
        if (![nowVal.lowercaseString containsString:rawToken]) return YES;
        return beforeTriggerValue && ![nowVal isEqual:beforeTriggerValue];
    };

    // 优先 O(1) 坐标命中探测主输入框正上方的弹出选取栏（不受长对话历史节点数限制）
    int hitRes = clickCompletionByHitTest(field, pid, sigil, skillName, skillTitle, isCollapsed);
    if (hitRes > 0) return hitRes;

    id win = attribute(field, kAXWindowAttribute);
    if (!win) return 0;
    id fieldObj = (__bridge id)field;
    NSRect fieldRect = elementRect(field);
    NSMutableArray *stack = [NSMutableArray arrayWithObject:win];
    id bestPress = nil;
    NSRect bestPressRect = NSZeroRect;
    id bestAny = nil;
    NSRect bestAnyRect = NSZeroRect;
    CGFloat bestDist = CGFLOAT_MAX;

    for (int i = 0; stack.count && i < 1800; i++) {
        id node = stack.lastObject;
        [stack removeLastObject];
        if ([node isEqual:fieldObj]) continue;
        AXUIElementRef el = (__bridge AXUIElementRef)node;
        NSString *role = attribute(el, kAXRoleAttribute);

        BOOL matched = NO;
        CFStringRef attrs[3] = {kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute};
        for (int a = 0; a < 3; a++) {
            id v = attribute(el, attrs[a]);
            if ([v isKindOfClass:NSString.class] && textMatchesSkillOrTitle(v, sigil, skillName, skillTitle)) {
                matched = YES;
                break;
            }
        }
        if (matched && !isDescendant(node, fieldObj)) {
            NSRect nr = elementRect(el);
            CGFloat dist = NSIsEmptyRect(nr) || NSIsEmptyRect(fieldRect)
                ? 9999.0
                : fabs(NSMidY(nr) - NSMinY(fieldRect)) + fabs(NSMinX(nr) - NSMinX(fieldRect)) * 0.25;
            if (dist < 420.0) {
                id clickable = nil;
                NSRect clickRect = nr;
                id cur = node;
                for (int up = 0; up < 4 && cur; up++, cur = attribute((__bridge AXUIElementRef)cur, kAXParentAttribute)) {
                    AXUIElementRef cel = (__bridge AXUIElementRef)cur;
                    NSString *cr = attribute(cel, kAXRoleAttribute);
                    if (supportsPress(cel) || [@[@"AXMenuItem", @"AXButton", @"AXRow"] containsObject:cr]) {
                        clickable = cur;
                        NSRect crRect = elementRect(cel);
                        if (!NSIsEmptyRect(crRect)) clickRect = crRect;
                        break;
                    }
                }
                if (clickable && dist < bestDist) {
                    bestDist = dist;
                    bestPress = clickable;
                    bestPressRect = clickRect;
                } else if (!bestAny && dist < 360.0) {
                    bestAny = node;
                    bestAnyRect = nr;
                }
            }
        }

        if (![@[@"AXStaticText", @"AXImage"] containsObject:role]) {
            NSArray *kids = attribute(el, kAXChildrenAttribute);
            if ([kids isKindOfClass:NSArray.class] && kids.count) {
                [stack addObjectsFromArray:kids];
            }
        }
    }

    if (bestPress) {
        if (AXUIElementPerformAction((__bridge AXUIElementRef)bestPress, kAXPressAction) == kAXErrorSuccess) {
            usleep(75000);
            if (isCollapsed()) return 2;
        }
        if (clickScreenPoint(bestPressRect)) {
            usleep(85000);
            if (isCollapsed()) return 2;
        }
        return 1;
    }
    if (bestAny) {
        if (clickScreenPoint(bestAnyRect)) {
            usleep(85000);
            if (isCollapsed()) return 2;
        }
        return 1;
    }
    return 0;
}
static BOOL postMoveToStart(pid_t pid) {
    // macOS 标准文首导航键：Cmd + UpArrow（keyCode 126），仅移动光标，绝不触发发送或修改文本
    return postKey(pid, 126, kCGEventFlagMaskCommand, nil);
}
BOOL ApplyInsertionChunks(id field, pid_t pid, NSDictionary *edit, BOOL (^stillValid)(void), BOOL (^windowStillValid)(void), NSString **outFailure, NSString **outNote) {
    BOOL (^winOk)(void) = windowStillValid ?: stillValid;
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
    // 先与正文留出分隔空格，再用真键码 + Unicode 逐字键入触发符与技能名唤醒编辑器补全菜单，
    // 随后在窗口中精确查找匹配候选项并通过 AXPressAction 点选为原生胶囊（严禁发送回车！）
    BOOL nativeTrigger = [edit[@"native_trigger_mode"] boolValue];
    NSString *sigil = edit[@"trigger_sigil"];
    NSString *skillName = edit[@"trigger_skill"];
    if (nativeTrigger && prior.length == 0 && sigil.length == 1 && skillName.length > 0) {
        NSString *currentVal = attribute(f, kAXValueAttribute);
        BOOL hasBody = [currentVal isKindOfClass:NSString.class] && currentVal.length > 0 && ![currentVal isEqual:@"\n"];
        if (hasBody) {
            if (!winOk() || !postUnicodeChunk(pid, @" ")) {
                if (outFailure) *outFailure = @"预留分隔空格失败";
                return NO;
            }
            usleep(15000);
            if (!winOk() || !postKey(pid, 123, 0, nil)) {
                if (outFailure) *outFailure = @"光标回退失败";
                return NO;
            }
            usleep(20000);
        }
        // 逐字发送真实物理键码 + Unicode，100% 触发 Lexical / ProseMirror / Tiptap 补全列表且不受中文输入法干扰。
        // 期间仅校验前台宿主与窗口未切换（允许同窗口弹出的补全菜单高亮项临时持有 AXFocusedUIElement）。
        NSString *fullSeq = [sigil stringByAppendingString:skillName];
        for (NSUInteger i = 0; i < fullSeq.length; i++) {
            unichar ch = [fullSeq characterAtIndex:i];
            CGEventFlags fl = 0;
            CGKeyCode kc = asciiKeyCode(ch, &fl);
            NSString *one = [NSString stringWithCharacters:&ch length:1];
            if (!winOk() || !postKey(pid, kc, fl, one)) {
                if (outFailure) *outFailure = @"指令字符输入失败（窗口已切换）";
                return NO;
            }
            usleep(i == 0 ? 55000 : 12000);
        }

        // 等待 160 ms 让 React/ProseMirror 完成列表过滤，再轮询最多 3 次点选原生胶囊
        NSString *skillTitle = [[edit[@"steps"] firstObject] isKindOfClass:NSDictionary.class]
            ? [edit[@"steps"] firstObject][@"title"] : nil;
        NSString *typedVal = attribute(f, kAXValueAttribute);
        usleep(160000);
        int pickRes = 0;
        for (int tries = 0; tries < 3 && winOk(); tries++) {
            pickRes = clickCompletionItem(f, pid, sigil, skillName, skillTitle, typedVal);
            if (pickRes == 2) break;
            usleep(90000);
        }
        if (outNote) {
            *outNote = pickRes == 2 ? @"原生标签已点击落定" :
                       pickRes == 1 ? @"检测到候选但编辑器未折叠" :
                       @"客户端补全弹窗未列出该指令";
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
