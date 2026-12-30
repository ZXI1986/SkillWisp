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
BOOL ApplyInsertionChunks(id field, pid_t pid, NSDictionary *edit, BOOL (^stillValid)(void)) {
    AXUIElementRef f = (__bridge AXUIElementRef)field;
    NSString *insert = edit[@"insert"], *prior = edit[@"replace"];
    NSArray<NSString *> *chunks = edit[@"chunks"];
    CFRange original, actual;
    pid_t owner = 0;
    if (!f || pid <= 0 || AXUIElementGetPid(f, &owner) != kAXErrorSuccess || owner != pid ||
        !insert || !prior || !stillValid() || !ReadSelectionRange(field, &original)) {
        return NO;
    }
    if ([insert rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) {
        NSString *old = attribute(f, kAXValueAttribute);
        if (prior.length || (![old isEqual:@""] && ![old isEqual:@"\n"]) ||
            ![edit[@"echo"] isEqual:[insert stringByAppendingString:old]] || !stillValid()) {
            return NO;
        }
        return AXUIElementSetAttributeValue(f, kAXValueAttribute, (__bridge CFStringRef)insert) == kAXErrorSuccess;
    }
    if (!selectRange(f, CFRangeMake(0, prior.length))) return NO;
    if (!stillValid() || !ReadSelectionRange(field, &actual) || actual.location != 0 || actual.length != prior.length ||
        (prior.length && ![prior isEqual:attribute(f, kAXSelectedTextAttribute)])) {
        if (stillValid()) selectRange(f, original);
        return NO;
    }
    if (!insert.length) {
        if (!prior.length || !stillValid()) return NO;
        CGEventRef down = CGEventCreateKeyboardEvent(NULL, 51, true);
        CGEventRef up = CGEventCreateKeyboardEvent(NULL, 51, false);
        BOOL ok = down && up;
        if (ok) {
            CGEventSetFlags(down, 0);
            CGEventSetFlags(up, 0);
            CGEventPostToPid(pid, down);
            CGEventPostToPid(pid, up);
        }
        if (down) CFRelease(down);
        if (up) CFRelease(up);
        return ok;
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
        if (!stillValid()) return NO;
        if (!postUnicodeChunk(pid, piece)) return NO;
        if (idx + 1 < chunks.count) usleep(3000);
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
