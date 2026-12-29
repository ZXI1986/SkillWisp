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

#import <NaturalLanguage/NaturalLanguage.h>
#import <sys/stat.h>

static BOOL has(NSString *s, NSString *pattern) {
    return s && [s rangeOfString:pattern options:NSRegularExpressionSearch|NSCaseInsensitiveSearch].location!=NSNotFound;
}
static NSString *replace(NSString *s,NSString *pattern,NSString *with) {
    NSRegularExpression *r=[NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive error:nil];
    return [r stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0,s.length) withTemplate:with];
}
static NSString *nameOf(NSDictionary *row){return ShortName(row[@"id"]).lowercaseString;}
NSArray *ReadFlows(NSString *path){
    NSData *d=[NSData dataWithContentsOfFile:path];
    id json=d?[NSJSONSerialization JSONObjectWithData:d options:0 error:nil]:nil;
    return [json isKindOfClass:NSArray.class]?json:@[];
}
NSArray *AllowedSkills(NSDictionary *rows,NSDictionary *prefs){
    NSMutableArray *result=[NSMutableArray array];
    if(![rows isKindOfClass:NSDictionary.class])return result;
    NSCountedSet *names=[NSCountedSet set];
    for(NSString *k in rows){
        NSDictionary *r=rows[k];
        if([r isKindOfClass:NSDictionary.class]&&[r[@"kind"] isEqual:@"技能"]&&
           [@[@"已注册",@"手动调用",@"本地文件"] containsObject:r[@"status"]])
            [names addObject:ShortName(k).lowercaseString];
    }
    for(NSString *key in [rows.allKeys sortedArrayUsingSelector:@selector(compare:)]){
        NSDictionary *r=rows[key];
        if(![r isKindOfClass:NSDictionary.class]||![r[@"kind"] isEqual:@"技能"]||
           ![@[@"已注册",@"手动调用",@"本地文件"] containsObject:r[@"status"]]||
           [prefs[@"rules"][key] isEqual:@"mute"]||!has(key,@"^[a-z0-9_.:+-]{1,140}$"))continue;
        NSString *name=ShortName(key).lowercaseString;
        if([@[@"command-assistant",@"grilling"] containsObject:name])continue;
        NSString *title=[r[@"title"] isKindOfClass:NSString.class]?r[@"title"]:ShortName(key);
        [result addObject:@{@"id":key,@"title":title,@"ambiguous":@([names countForObject:name]>1),@"desc":[r[@"desc"] isKindOfClass:NSString.class]?r[@"desc"]:@""}];
    }
    return result;
}

// Keep vectors for public examples and skill metadata only. Never cache queries.
static NSData *vector(NLEmbedding *e,NSString *s) {
    NSMutableData *d=[NSMutableData dataWithLength:e.dimension*sizeof(float)];
    if(![e getVector:d.mutableBytes forString:s])return nil;
    float *v=d.mutableBytes;double n=0;
    for(NSUInteger i=0;i<e.dimension;i++)n+=v[i]*v[i];
    if(n<=0)return nil;
    double scale=1/sqrt(n);
    for(NSUInteger i=0;i<e.dimension;i++)v[i]*=scale;
    return d;
}
static NSString *semantic(NSString *sentence,NSArray *pool,NSDictionary *examples){
    if(!examples.count||sentence.length<4||sentence.length>180)return nil;
    BOOL zh=has(sentence,@"[一-龥]");
    NSString *lang=zh?NLLanguageSimplifiedChinese:NLLanguageEnglish;
    static NSMutableDictionary *encoders;
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once,^{encoders=[NSMutableDictionary dictionary];cache=[NSCache new];cache.countLimit=650;});
    NLEmbedding *encoder=encoders[lang];
    if(!encoder){
        encoder=[NLEmbedding sentenceEmbeddingForLanguage:lang];
        if(!encoder)return nil;
        encoders[lang]=encoder;
    }
    NSData *q=vector(encoder,sentence);
    if(!q)return nil;
    const float *a=q.bytes;
    float best=0,runner=0;NSString *winner=nil;
    for(NSDictionary *row in [pool arrayByAddingObject:@{@"id":@"_none"}]){
        NSString *name=nameOf(row);
        NSArray *samples=examples[name]?:@[row[@"title"],row[@"desc"]];
        float top=0;
        for(NSString *s in samples){
            if(s.length<4 || has(s,@"[一-龥]")!=zh)continue;
            NSData *data=[cache objectForKey:s];
            if(!data){data=vector(encoder,s);if(data)[cache setObject:data forKey:s];}
            if(data.length!=q.length)continue;
            const float *b=data.bytes;float sim=0;
            for(NSUInteger j=0;j<q.length/sizeof(float);j++)sim+=a[j]*b[j];
            top=MAX(top,sim);
        }
        if(top>best){runner=best;best=top;winner=name;}
        else runner=MAX(top,runner);
    }
    return best >= (zh ? .965 : .78) && best-runner >= (zh ? .009 : .035) && ![winner isEqual:@"_none"]?winner:nil;
}

NSDictionary *ProjectHints(NSURL *directory){
    // Explicit user selection only. No recursive traversal or symlink following.
    NSMutableSet *hints=[NSMutableSet set];BOOL discuss=NO;
    for(NSString *file in @[@"AGENTS.md",@"DECISIONS.md",@"README.md",@"package.json",@"Package.swift",@"pyproject.toml",@"Cargo.toml"]){
        NSURL *url=[directory URLByAppendingPathComponent:file];
        struct stat st;
        if(lstat(url.fileSystemRepresentation,&st)||!S_ISREG(st.st_mode))continue;
        if([file isEqual:@"Package.swift"])[hints addObject:@"native"];
        if([file isEqual:@"package.json"])[hints addObject:@"web"];
        if(![file hasSuffix:@".md"]&&![file isEqual:@"package.json"]){[hints addObject:@"code"];continue;}
        if(st.st_size>65536)continue;
        NSString *s=[NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil];
        if(has(s,@"财务|经营分析|revenue"))[hints addObject:@"finance"];
        if(has(s,@"react|vue|前端|网页"))[hints addObject:@"web"];
        if(has(s,@"液态玻璃|glass|swiftui"))[hints addObject:@"glass"];
        if(has(s,@"先讨论|先确认|先梳理|先做需求|需求阶段只读"))discuss=YES;
    }
    return @{@"tags":hints.allObjects,@"discuss":@(discuss)};
}
NSString *Instruction(NSArray *steps,BOOL discuss){
    if(!steps.count)return @"";
    NSMutableArray *names=[NSMutableArray array];
    for(NSDictionary *r in steps){
        NSString *skill=[r[@"ambiguous"] boolValue]?r[@"id"]:ShortName(r[@"id"]);
        [names addObject:[@"$" stringByAppendingString:skill]];
    }
    NSString *prefix=[names componentsJoinedByString:@" "];
    if(discuss)return [prefix stringByAppendingString:@" 只讨论需求，不改代码。实施前先给计划，等我确认。 "];
    return [prefix stringByAppendingString:steps.count>1?@" 按顺序从第一步开始，后续等我确认。 ":@" "];
}
NSString *Reason(NSDictionary *r){
    NSDictionary *why=@{@"grill-me":@"先用提问厘清目标与限制",@"impeccable":@"检查布局、层次与可读性",
      @"ui-ux-pro-max":@"细化视觉风格、配色与字体",@"make-interfaces-feel-better":@"打磨动效与操作反馈",
      @"spreadsheets":@"先整理数字、核算和汇总数据",@"presentations":@"把结论转成适合展示的页面",
      @"imagegen":@"把描述转为图片或图标",@"code-review":@"复核改动与遗漏",@"prototype":@"先验证界面结构和操作路径"};
    return why[nameOf(r)]?:[NSString stringWithFormat:@"与「%@」的任务描述相符",r[@"title"]];
}
static NSArray *clauses(NSString *s){
    NSString *split=replace(s,@"(?:[，。；;！!？?\\n,]+|然后|之后再|接下来|接着|最后|并且|再帮我|但是|不过|而是|只想|(?=再做|再给|再把|改为|改成|换成|先讨论|先探讨|先聊聊)|\\bthen\\b|\\bbut\\b)",@"\n");
    NSMutableOrderedSet *pieces=[NSMutableOrderedSet orderedSet];
    for(NSString *item in [split componentsSeparatedByString:@"\n"]){
        NSString *trim=[item stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(trim.length<2)continue;
        for(NSUInteger k=0;k<trim.length;){
            NSUInteger n=MIN(170,trim.length-k);
            NSRange r=[trim rangeOfComposedCharacterSequencesForRange:NSMakeRange(k,n)];
            [pieces addObject:[trim substringWithRange:r]];
            if(NSMaxRange(r)==trim.length)break;
            k=NSMaxRange(r)-MIN(12,n/2);
            if(k<=r.location)k=NSMaxRange(r);
        }
    }
    return pieces.array;
}
static void addStep(NSMutableArray *steps,NSDictionary *row){
    if(!row||steps.count>=6)return;
    for(NSDictionary *x in steps)if([nameOf(x) isEqual:nameOf(row)])return;
    [steps addObject:row];
}
static NSString *canonical(NSString *s){
    return replace(normalized(s),@"一(个|张|份|套|幅)|那么一个|这么一个",@"$1");
}
BOOL Sensitive(NSString *s){
    return has(s,@"私钥|验证码|密码|口令|密钥|password|passwd|bearer\\s+|sk-[a-z0-9_-]{12,}|gh[pousr]_|github_pat_|(?:access[_-]?token|api[_-]?key|secret|token|authorization)\\s*[:=]|-----BEGIN[^\\n]*PRIVATE KEY|银行卡|身份证");
}
static BOOL manual(NSString *s){
    if(Sensitive(s))return YES;
    return has(s,@"^(?:/|请使用技能「|建议流程「)|(?:^|\\s)[$@][a-zA-Z]|暂停推荐|不推荐技能|不用技能|不要推荐|不要用技能|无需推荐|\\x{fffc}|sk-[a-z0-9_-]{12,}|password\\s*=|私钥|验证码|access[_-]?token\\s*[:=]|bearer\\s+\\S+");
}
static NSInteger lexical(NSDictionary *row,NSString *text,NSDictionary *rules){
    NSString *name=nameOf(row);
    NSArray *terms=rules[name];
    for(NSString *k in rules)if([k hasPrefix:@"*"]&&[name hasSuffix:[k substringFromIndex:1]])terms=rules[k];
    NSInteger score=includes(text,row[@"title"])?16:0;
    if(name.length>=4&&includes(text,name))score=MAX(score,12);
    for(NSString *term in terms)if(includes(text,[term containsString:@"一"]?canonical(term):term))score=MAX(score,4+(NSInteger)MIN(term.length,9));
    if(!terms&&!score){
        for(NSString *word in [row[@"desc"] componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet]){
            if(word.length>=5&&includes(text,word)){score=5;break;}
        }
    }
    return score;
}


NSDictionary *Recommend(NSString *draft, NSDictionary *rows, NSDictionary *prefs, NSDictionary *rules, NSDictionary *ctx){
    if(![draft isKindOfClass:NSString.class]||draft.length<2||draft.length>65536||manual(draft))return @{};
    NSString *all=normalized(draft);
    if(has(all,@"^(晚安|早上好|辛苦了|明天再聊吧，晚安|先不用做|先别做|先不做|暂时不用做|只是聊聊|随便聊聊|好的?|谢谢|嗯|行|ok|收到|明白了|知道了|算了|可以的?|先这样|不用了|没问题)[。！!]*$"))return @{};
    NSArray *pool=AllowedSkills(rows,prefs);
    if(!pool.count)return @{};
    NSMutableDictionary *index=[NSMutableDictionary dictionary];
    for(NSDictionary *r in pool){
        if([r[@"ambiguous"] boolValue])continue;
        NSString *name=nameOf(r);index[name]=r;
        for(NSString *suffix in @[@"finance-dashboard",@"product-review",@"liquid-glass"])
            if([name hasSuffix:suffix])index[suffix]=r;
        if([all containsString:[@"用" stringByAppendingString:name]])return @{};
    }
    BOOL advance=has(all,@"下一步|这步完成|已完成|做完了|完成了|已搞定|已经做好|需求明确了|需求已确认|^nextstep");
    BOOL gated=[ctx[@"hold"] boolValue]&&advance&&!has(all,@"确认|需求明确|同意");
    if(gated)advance=NO;
    BOOL follow=gated||advance||has(all,@"^((好的?|嗯)[，,]?)?(继续|接着来|接下来呢|接下来做什么|然后呢|还有呢|往下走)[吧吗呢。？?！!]*$");
    NSMutableArray *steps=[NSMutableArray array];
    NSArray *prior=ctx[@"prior"];
    if(follow&&prior.count&&!has(all,@"不要|先别|不用|换个")){
        for(NSUInteger i=advance?1:0;i<prior.count;i++){
            NSDictionary *r=index[ShortName(prior[i]).lowercaseString];
            if([r[@"id"] isEqual:prior[i]])addStep(steps,r);
        }
        if(steps.count && (all.length<12||!has(all,@"做个|换成|改成|帮我|需要|现在想")))
            return @{@"steps":steps,@"resume":@YES,@"hold":advance?@NO:ctx[@"hold"]?:@NO};
    }
    [steps removeAllObjects];
    if(follow && all.length<10 && !has(all,@"帮我|还要|改为|换成|做个|需要"))return @{};
    if(all.length<4&&!has(all,@"图标|画图|排错|ppt|pdf|海报"))return @{};
    BOOL hold=has(all,@"只聊|只探讨|先(聊|讨论|探讨|梳理需求|想想|分析需求)|只(讨论|聊聊|探讨)|不(要|用|着急)?(动手|实施|写代码|改代码|开发|执行)|别(动手|急着做|写代码|开发)|暂缓实施|需求还没|先问我|discussonly");
    BOOL idea=has(all,@"想做|想搞|帮我想|想开发|构思|能否做|能不能做|想搭|想建");
    BOOL artifact=has(all,@"图标|海报|头像|插画|logo|icon|ppt|演示|表格|文档|汇报");
    BOOL explicitFlow=has(all,@"工作流|流程推荐|组合技能|技能组合|全流程");
    BOOL projectTask=has(all,@"这个项目|本项目|当前项目|项目里|这个系统|本系统|这个页面");
    NSArray *tags=ctx[@"project"][@"tags"];
    if(projectTask&&[ctx[@"project"][@"discuss"] boolValue]&&idea)hold=YES;
    NSMutableSet *omit=[NSMutableSet set],*stars=[NSMutableSet set];
    for(NSArray *fav in prefs[@"stars"])if([fav isKindOfClass:NSArray.class])[stars addObjectsFromArray:fav];
    NSArray *parts=clauses(draft);
    // Keep high-information clauses throughout the draft, with evenly spaced context.
    NSMutableIndexSet *important=[NSMutableIndexSet indexSet];
    [parts enumerateObjectsUsingBlock:^(NSString *piece,NSUInteger i,BOOL *stop){
        if(has(piece,@"帮我|请|需要|希望|想要|能不能|能否|不要|不用|暂不|只讨论|给我|整理|设计|生成|优化|分析|改进|做个|做一|再做|汇总|做成|不够|报错|崩溃|\\b(please|could|need|make|fix)\\b"))
            [important addIndex:i];
    }];
    if(parts.count>96){
        NSMutableIndexSet *keep=[NSMutableIndexSet indexSet];
        for(NSUInteger n=0;n<32;n++)[keep addIndex:n*(parts.count-1)/31];
        [important enumerateIndexesUsingBlock:^(NSUInteger i,BOOL *stop){
            if(keep.count<96)[keep addIndex:i];else *stop=YES;
        }];
        for(NSUInteger i=0;keep.count<96;i++)[keep addIndex:i%2?i/2:parts.count-1-i/2];
        parts=[parts objectsAtIndexes:keep];
        [important removeAllIndexes];
        for(NSUInteger i=0;i<parts.count;i++)if(has(parts[i],@"请|帮我|需要|做成|生成|不够|想要|讨论|希望|优化|不要"))[important addIndex:i];
    }
    BOOL design=has(all,@"界面|页面|排版|视觉|外观|样式|浮条|弹窗|(?:ui|ux)(?![a-z])|布局|配色|控件|菜单|导航栏|网页");
    BOOL dissatisfied=has(all,@"不够|老气|过时|难看|太土|很土|不好看|不太好看|不协调|不美观|太乱|有点乱|有点土|太挤|很挤|凌乱|拥挤|粗糙|杂乱|违和|别扭|不舒服|不精致|不优雅|太丑|像半成品|廉价感|乱糟糟|丑|cluttered|ugly|looksdated");
    BOOL visual=design&&dissatisfied&&!has(all,@"不要.{0,6}(设计|美化|改界面|改ui)|不需要.{0,4}(设计|美化)|只是举例|只是测试|举个例子");
    BOOL ambiguous=has(all,@"不太对|怎么办|总觉得|不方便|太麻烦|看不懂|不够|怎么弄|有点怪");
    NSString *sensitivity=ctx[@"sensitivity"]?:@"balanced";
    BOOL quiet=[sensitivity isEqual:@"quiet"],active=[sensitivity isEqual:@"active"];
    BOOL smart=![ctx[@"mode"] isEqual:@"light"];
    NSMutableDictionary *scores=[NSMutableDictionary dictionary],*positions=[NSMutableDictionary dictionary];
    NSMutableSet *positive=[NSMutableSet set];
    NSDictionary *(^worker)(NSDictionary *)=ctx[@"worker"];
    NSMutableArray *queries=[NSMutableArray array];
    if(smart&&worker){
        if(parts.count>1&&draft.length<=480)[queries addObject:draft];
        [important enumerateIndexesUsingBlock:^(NSUInteger i,BOOL *stop){
            if(queries.count<10)[queries addObject:parts[i]];else *stop=YES;
        }];
        if(parts.count&&![queries containsObject:parts.lastObject])[queries addObject:parts.lastObject];
        for(NSString *sentence in parts)if(queries.count<12&&![queries containsObject:sentence])[queries addObject:sentence];
    }
    NSArray *matches=queries.count?worker(@{@"texts":queries})[@"matches"]:nil;
    NSDictionary *whole=(queries.count&&[queries[0] isEqual:draft]&&matches.count)?matches.firstObject:nil;
    BOOL uncertain=NO;
    NSString *weakName=nil;
    NSUInteger pos=0;
    for(NSString *sentence in parts){
        ++pos;
        NSString *text=canonical(sentence);
        BOOL negative=has(text,@"不要|不用|不需要|不想|先别|别再|不急着|不着急|不做|不画|暂缓|跳过|无需|禁止|不必|忽略|别画|别做|don['’]?t|donot|skip|without|暂不做|不要再|不再做");
        BOOL past=has(text,@"举个例子|例如|比如|只是举例|已(经)?(用过|做好|做完|完成|处理完|分析完|生成了)|刚才(是|在)|只(是|是在)测试|刚刚是在");
        BOOL blocked=negative||past;
        BOOL meaningful=has(text,@"提交|程序|汇总|讲给|加总|退出|打开|整理|按月|我|请|想|做|帮|先|需要|要|再|优化|设计|分析|问题|结果|生成|准备|看看|讨论|汇报|怎么|[a-z]{4,}");
        NSString *target=nil;
        NSUInteger qi=[queries indexOfObject:sentence];
        if(qi<matches.count){
            NSDictionary *hit=matches[qi];
            float confidence=[hit[@"score"] floatValue], gap=[hit[@"margin"] floatValue];
            if(confidence>=.68&&gap>=.06)target=hit[@"name"];
            else if(confidence>=(active?.53:.60)&&gap>=.01&&index[hit[@"name"]]&&!blocked&&meaningful){
                weakName=hit[@"name"];
            }
        }
        if(!target&&smart&&meaningful&&(qi!=NSNotFound||pos<=5||pos+7>parts.count)){
            target=semantic(sentence,pool,ctx[@"examples"]);
        }
        if(has(text,@"(梳理|理清|讨论).{0,6}需求|需求.{0,5}(理清|梳理)|先问我"))target=@"grill-me";
        BOOL literal=NO;
        if(target){
            for(NSDictionary *r in pool)if(lexical(r,text,rules)>0&&![nameOf(r) isEqual:target]){literal=YES;break;}
        }
        for(NSDictionary *r in pool){
            NSString *k=nameOf(r);
            NSInteger score=lexical(r,text,rules);
            if([k isEqual:@"grill-me"]&&artifact&&!hold&&!has(all,@"需求|系统|后台|平台|产品设计|业务流程|管理工具|工作流"))score=0;
            if([k isEqual:@"grill-me"]&&idea&&!hold&&
               !has(all,@"后台|系统|产品|想法|需求|管理|帮我想|网站|程序|平台|应用|软件|工具|项目|app|东西|方案|功能|服务|机器人|小程序|看板"))score=0;
            if([k isEqual:target]&&(score||!literal))score+=score?5:7;
            if([k isEqual:@"grill-me"]&&has(text,@"问我.{0,5}问题|理清.{0,4}想法"))score=20;
            if([k isEqual:@"grill-me"]&&has(text,@"(梳理|理清|讨论).{0,6}需求|需求.{0,5}(理清|梳理)"))score=18;
            if(!score)continue;
            if(blocked){[omit addObject:k];continue;}
            if([k isEqual:@"grill-me"]&&(idea||hold))score+=18;
            if([k hasSuffix:@"finance-dashboard"])score+=10;
            if([k isEqual:@"prototype"]&&[text containsString:@"后台"])score+=6;
            if([prefs[@"rules"][r[@"id"]] isEqual:@"prefer"])score+=10;
            if([stars containsObject:r[@"id"]])score+=2;
            if(!positions[k])positions[k]=@(pos);
            scores[k]=@(MAX(score,[scores[k] integerValue]));
            [positive addObject:k];
        }
    }
    for(NSString *alias in index.allKeys)if([omit containsObject:nameOf(index[alias])])[index removeObjectForKey:alias];
    if(visual){
        if(!has(all,@"创建技能|开发技能|编写技能|制作技能|创建skill|修改技能")){
            [scores removeObjectForKey:@"skill-creator"];[index removeObjectForKey:@"skill-creator"];
        }
        if(!has(all,@"动效|动画|过渡|交互反馈|微交互"))[scores removeObjectForKey:@"make-interfaces-feel-better"];
        for(NSString *n in @[@"impeccable",@"ui-ux-pro-max"]){
            if(index[n]){scores[n]=[n isEqual:@"impeccable"]?@40:@35;positions[n]=@0;}
        }
    }
    NSString *topic=whole[@"name"];
    if(!scores.count&&topic&&index[topic]&&[whole[@"score"] floatValue]>=.7&&[whole[@"margin"] floatValue]>=.06&&!omit.count){
        scores[topic]=@8;positions[topic]=@1;
    }
    if(!scores.count&&weakName&&index[weakName]&&!omit.count&&!hold&&!quiet){
        uncertain=YES;scores[weakName]=@4;positions[weakName]=@1;
    }
    if(hold||[scores[@"grill-me"] integerValue]>=18){
        if(scores[@"grill-with-docs"])addStep(steps,index[@"grill-with-docs"]);
        else addStep(steps,index[@"grill-me"]?:index[@"grill-with-docs"]);
    }
    BOOL finance=has(all,@"财务|经营|毛利|营收|利润|销售数据")||(projectTask&&[tags containsObject:@"finance"]);
    BOOL dashboard=has(all,@"看板|驾驶舱|仪表盘|分析平台|总览|大屏");
    NSDictionary *special=finance&&dashboard?index[@"finance-dashboard"]:nil;
    if(special&&![omit containsObject:@"dashboard-design"]){
        NSString *k=nameOf(special);scores[k]=@24;positions[k]=positions[@"dashboard-design"]?:positions[k]?:@1;
        [scores removeObjectForKey:@"dashboard-design"];
    }
    if(projectTask&&has(all,@"界面|风格|外观|样式|改版|页面")){
        if([tags containsObject:@"glass"])addStep(steps,index[@"liquid-glass"]);
        if([tags containsObject:@"web"]||[tags containsObject:@"native"])addStep(steps,index[@"impeccable"]);
    }
    if(projectTask&&tags.count&&has(all,@"检查|把关|审查|质量"))addStep(steps,index[@"code-review"]);
    // A named saved workflow keeps the user's own order. Resolve only available skills.
    for(id f in ctx[@"flows"]){
        if(![f isKindOfClass:NSArray.class]||[f count]!=2||![f[0] isKindOfClass:NSString.class]||![f[1] isKindOfClass:NSString.class])continue;
        if(!includes(all,f[0]))continue;
        for(NSString *n in [f[1] componentsSeparatedByString:@" "])addStep(steps,index[ShortName(n).lowercaseString]);
        break;
    }
    if(special&&hold&&dashboard&&scores[nameOf(special)]){
        [scores removeObjectForKey:@"impeccable"];
        if(![all containsString:@"原型"])[scores removeObjectForKey:@"prototype"];
    }
    NSArray *ordered=[scores.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a,NSString *b){
        NSComparisonResult c=[positions[a] compare:positions[b]];
        if(c==NSOrderedSame)c=[scores[b] compare:scores[a]];
        return c==NSOrderedSame?[a compare:b]:c;
    }];
    BOOL product=dashboard||has(all,@"后台|网站|平台|产品|应用|软件|系统");
    if((explicitFlow||idea)&&product&&has(all,@"业务概念|统一口径|领域|术语|数据口径|业务模型|完整工作流"))
        addStep(steps,index[@"domain-modeling"]);
    if([ordered containsObject:@"spreadsheets"]&&[ordered containsObject:@"presentations"]&&
       [positions[@"spreadsheets"] isEqual:positions[@"presentations"]]&&
       !has(all,@"先.*(ppt|演示).*再.*(表格|excel)"))addStep(steps,index[@"spreadsheets"]);
    for(NSString *k in ordered){
        if([k isEqual:@"grill-me"]&&[positive containsObject:@"grill-with-docs"])continue;
        if(hold&&[k isEqual:@"tdd"])continue;
        addStep(steps,index[k]);
    }
    if(steps.count&&(idea||explicitFlow)&&product&&(dashboard||explicitFlow)){
        addStep(steps,index[@"product-review"]);addStep(steps,index[@"plan"]);
    }
    if(steps.count&&explicitFlow&&[positive containsObject:@"diagnosing-bugs"]){
        addStep(steps,index[@"tdd"]);addStep(steps,index[@"code-review"]);
    }
    if(steps.count&&explicitFlow&&[positive containsObject:@"prototype"])addStep(steps,index[@"impeccable"]);
    if(explicitFlow&&steps.count==1){
        for(NSArray *fav in prefs[@"stars"]){
            if(![fav isKindOfClass:NSArray.class]||![fav.firstObject isEqual:[steps firstObject][@"id"]])continue;
            for(NSString *key in fav){
                if(![key isKindOfClass:NSString.class])continue;
                NSDictionary *r=index[ShortName(key).lowercaseString];
                if([r[@"id"] isEqual:key])addStep(steps,r);
            }
            if(steps.count>1)break;
        }
    }
    BOOL deep=NO;
    BOOL reconsider=!visual&&!hold&&!follow&&!omit.count&&(uncertain||ambiguous||(!steps.count&&all.length>6)||explicitFlow||parts.count>=5);
    if(worker&&([ctx[@"mode"] isEqual:@"deep"]||([ctx[@"allow7B"] boolValue]&&smart))&&reconsider){
        void (^preview)(NSDictionary *)=ctx[@"preview"];
        if(preview&&steps.count&&!uncertain)preview(@{@"steps":[steps copy],@"hold":@(hold)});
        NSMutableArray *names=[NSMutableArray array];
        for(NSDictionary *r in pool)if(index[nameOf(r)])[names addObject:nameOf(r)];
        NSString *input=draft;
        if(draft.length>2400){
            NSRange a=[draft rangeOfComposedCharacterSequencesForRange:NSMakeRange(0,1050)];
            NSRange b=[draft rangeOfComposedCharacterSequencesForRange:NSMakeRange(draft.length-1300,1300)];
            input=[queries componentsJoinedByString:@"，"];
            if(!input.length)input=[NSString stringWithFormat:@"%@ … %@",[draft substringWithRange:a],[draft substringWithRange:b]];
        }
        if(names.count){
            NSArray *proposed=worker(@{@"deep":@YES,@"names":names,@"text":input})[@"deep"];
            NSMutableArray *filtered=[NSMutableArray array];
            for(NSString *k in proposed)if([names containsObject:k])addStep(filtered,index[k]);
            if(filtered.count){
                deep=YES;
                if(uncertain){[steps removeAllObjects];uncertain=NO;}
                for(NSDictionary *r in steps)addStep(filtered,r);
                steps=filtered;
            }
        }
    }
    if(hold&&steps.count&&!([nameOf(steps[0]) hasPrefix:@"grill-"]))return @{};
    if(!hold&&steps.count==1&&!explicitFlow&&has(all,@"^我(只是|刚才|刚刚).{0,4}测试"))return @{};
    if(quiet&&steps.count==1&&[scores[nameOf(steps.firstObject)] integerValue]<8&&!hold&&!deep&&!visual&&![ctx[@"manual"] boolValue])uncertain=YES;
    return @{@"steps":steps,@"visual":@(visual),@"weak":@(uncertain),@"reconsider":@(reconsider),@"hold":@(hold),@"deep":@(deep),@"omit":omit.allObjects,@"project":@(projectTask&&tags.count>0)};
}
NSArray *Matches(NSString *draft,NSDictionary *rows,NSDictionary *prefs,NSDictionary *rules){
    return Recommend(draft,rows,prefs,rules,@{})[@"steps"]?:@[];
}
