#import "Match.h"
NSDictionary *ReadJSON(NSString *path) {
    NSData *bytes=[NSData dataWithContentsOfFile:path];
    id parsed=bytes ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil] : nil;
    return [parsed isKindOfClass:NSDictionary.class] ? parsed : @{};
}
NSString *ShortName(NSString *identifier) {
    return [[identifier componentsSeparatedByString:@":"] lastObject];
}
static NSString *normalized(NSString *s) {
    return [[[s lowercaseString] componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] componentsJoinedByString:@""];
}
static BOOL includes(NSString *text, NSString *term) {
    NSString *word=normalized(term);
    return word.length>=2 && [text containsString:word];
}
NSArray<NSDictionary *> *Matches(NSString *draft, NSDictionary *rows, NSDictionary *prefs, NSDictionary *rules) {
    if (!draft.length || draft.length>4096 || ![rows isKindOfClass:NSDictionary.class]) return @[];
    NSString *text=normalized(draft);
    if (text.length<4 || [text hasPrefix:@"/"] || [text containsString:@"请使用技能「"] ||
        [text containsString:@"暂停推荐"] || [text containsString:@"不推荐技能"] ||
        [text containsString:@"不用技能"] || [text containsString:@"不要推荐"] ||
        [text containsString:@"\uFFFC"]) return @[];
    if ([draft rangeOfString:@"(?i)(^|\\s)[$@][a-zA-Z]|sk-[a-z0-9_-]{12,}|password\\s*=|私钥|验证码|access[_-]?token\\s*[:=]" options:NSRegularExpressionSearch].location!=NSNotFound) return @[];
    NSMutableArray *found=[NSMutableArray array];
    NSMutableSet *stars=[NSMutableSet set];
    for (id group in prefs[@"stars"]) if ([group isKindOfClass:NSArray.class]) [stars addObjectsFromArray:group];
    for (NSString *key in rows) {
        if ([key rangeOfString:@"^[A-Za-z0-9_.:+-]{1,140}$" options:NSRegularExpressionSearch].location==NSNotFound) continue;
        NSDictionary *r=rows[key];
        if (![r isKindOfClass:NSDictionary.class] || ![r[@"kind"] isEqual:@"技能"] ||
            ![@[@"已注册",@"手动调用",@"本地文件"] containsObject:r[@"status"]]) continue;
        NSString *name=ShortName(key).lowercaseString;
        if ([@[@"command-assistant",@"grilling"] containsObject:name]) continue;
        if ([text containsString:[@"用" stringByAppendingString:name]]) return @[];
        NSString *pref=prefs[@"rules"][key];
        if ([pref isEqual:@"mute"]) continue;
        NSInteger score=0;
        NSString *title=[r[@"title"] isKindOfClass:NSString.class]?r[@"title"]:name;
        if (includes(text,title)) score=16;
        if(name.length>=4 && includes(text,name))score=MAX(score,12);
        NSArray *terms=rules[name];
        for(NSString *k in rules) if ([k hasPrefix:@"*"]&&[name hasSuffix:[k substringFromIndex:1]]) terms=rules[k];
        for (NSString *word in terms) if(includes(text,word)) score+=4+MIN((NSInteger)word.length,6);
        for(NSString *part in [name componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"-_."]]){
            if(part.length>=5 && ![@[@"skill",@"skills",@"assistant",@"design",@"create",@"with",@"tools"] containsObject:part] && includes(text,part))score+=5;
        }
        if(!terms && score==0){
            NSString *desc=[r[@"desc"] isKindOfClass:NSString.class]?r[@"desc"]:@"";
            NSArray *tokens=[desc componentsSeparatedByCharactersInSet:[NSCharacterSet.alphanumericCharacterSet invertedSet]];
            for(NSString *word in tokens) if(word.length>=5 && includes(text,word)) {score=5;break;}
            for (NSUInteger j=0;j+3<=title.length && !score;j++) {
                NSString *piece=[title substringWithRange:NSMakeRange(j,3)];
                if([piece rangeOfString:@"^[一-龥]{3}$" options:NSRegularExpressionSearch].location!=NSNotFound && includes(text,piece))score=5;
            }
        }
        if(!score)continue;
        if([name isEqual:@"grill-me"] && ([text containsString:@"想做"]||[text containsString:@"帮我想"]))score+=18;
        if([name hasSuffix:@"finance-dashboard"])score+=10;
        if([name isEqual:@"prototype"]&&[text containsString:@"后台"])score+=5;
        if([pref isEqual:@"prefer"])score+=15;
        if([stars containsObject:key])score+=3;
        [found addObject:@{@"id":key,@"title":title,@"score":@(score)}];
    }
    [found sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){
        NSComparisonResult n=[b[@"score"] compare:a[@"score"]];
        return n==NSOrderedSame?[a[@"id"] compare:b[@"id"]]:n;
    }];
    NSMutableArray *out=[NSMutableArray array];NSMutableSet *seen=[NSMutableSet set];
    for(NSDictionary *entry in found){
        NSString *n=ShortName(entry[@"id"]).lowercaseString;
        if([seen containsObject:n])continue;
        [out addObject:entry];[seen addObject:n];if(out.count==3)break;
    }
    return out;
}
