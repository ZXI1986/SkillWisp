#import "../Sources/Match.h"

static NSDictionary *rules;
static NSMutableDictionary *pool;
static NSUInteger checks;
static void verify(NSString *text, NSDictionary *ctx, NSString *expected) {
    NSDictionary *plan=Recommend(text,pool,@{},rules,ctx);
    NSString *ids=[[plan[@"steps"] valueForKey:@"id"] componentsJoinedByString:@","]?:@"";
    if(![ids isEqual:expected]){
        NSLog(@"Expected %@ for %@, got %@",expected,[text substringToIndex:MIN(25,text.length)],ids);abort();
    }
    checks++;
}
int main(void){@autoreleasepool{
    rules=ReadJSON(@"Center/assets/intents.json");
    pool=[NSMutableDictionary dictionary];
    for(NSString *name in [@"grill-me grill-with-docs spreadsheets presentations imagegen domain-modeling prototype impeccable code-review tdd diagnosing-bugs dashboard-design studio-finance-dashboard studio-product-review plan" componentsSeparatedByString:@" "]){
        pool[name]=@{@"kind":@"技能",@"status":@"已注册",@"title":name};
    }
    verify(@"我要做一个图标",@{},@"imagegen");
    verify(@"我想做一个应用图标",@{},@"imagegen");
    verify(@"我刚才只是在测试悬浮推荐，先别画图标，先讨论需求",@{},@"grill-me");
    verify(@"我已经用过表格了，不要做 PPT，先讨论需求",@{},@"grill-me");
    verify(@"先读 Excel，汇总分析后再给老板做一份汇报",@{},@"spreadsheets,presentations");
    verify(@"先做 PPT，再处理 Excel",@{},@"presentations,spreadsheets");
    verify(@"先讨论需求，先别写代码，之后出原型，最后界面设计",@{},@"grill-me,prototype,impeccable");
    verify(@"我要做一套财务驾驶舱改版",@{@"flows":@[@[@"财务驾驶舱改版",@"grill-me studio-finance-dashboard studio-product-review plan"]]},@"grill-me,studio-finance-dashboard,studio-product-review,plan");
    verify(@"先不做图标，改成做一份汇报",@{},@"presentations");
    verify(@"讨论需求并记录需求沉淀",@{},@"grill-with-docs");
    verify(@"合同已签",@{},@"");
    verify(@"不要推荐，帮我做PPT",@{},@"");
    verify(@"先用 $imagegen 设计一个图标",@{},@"");
    verify(@"请使用技能「imagegen」协助我。做图标",@{},@"");
    verify(@"建议流程「imagegen → presentations」。做图标再做 PPT",@{},@"");
    verify(@"排查闪退问题，给我完整工作流",@{},@"diagnosing-bugs,tdd,code-review");
    verify(@"先把产品需求理清，再出原型，再做界面设计",@{},@"grill-me,prototype,impeccable");
    NSString *longText=[@"背景说明。" stringByPaddingToLength:10000 withString:@"这是一些背景。" startingAtIndex:0];
    verify([longText stringByAppendingString:@"。先把表格汇总分析，再做一份PPT"],@{},@"spreadsheets,presentations");
    NSDictionary *state=@{@"prior":@[@"spreadsheets",@"presentations"]};
    verify(@"继续",state,@"spreadsheets,presentations");
    verify(@"下一步",state,@"presentations");
    verify(@"这步完成了",state,@"presentations");
    verify(@"下一步",@{},@"");
    verify(@"换个任务，我要做一个图标",state,@"imagegen");
    verify(@"继续",@{@"prior":@[@"missing",@"presentations"]},@"presentations");
    verify(@"继续",@{@"prior":@[@"grill-me",@"prototype"],@"hold":@YES},@"grill-me,prototype");
    verify(@"这个项目的看板",@{@"project":@{@"tags":@[@"finance"]}},@"studio-finance-dashboard");
    verify(@"下一步",@{@"prior":@[@"grill-me",@"prototype"],@"hold":@YES},@"grill-me,prototype");
    verify(@"需求已确认，下一步",@{@"prior":@[@"grill-me",@"prototype"],@"hold":@YES},@"prototype");
    verify(@"这个项目的看板",@{},@"dashboard-design");
    verify(@"给软件换个小标志",@{@"worker":^NSDictionary *(NSDictionary *input){
        return @{@"matches":@[@{@"name":@"imagegen",@"score":@.9,@"margin":@.3}]};
    }},@"imagegen");
    verify(@"看看这批材料应该用什么",@{@"mode":@"deep",@"worker":^NSDictionary *(NSDictionary *input){
        return @{@"deep":@[@"missing",@"presentations",@"presentations"]};
    }},@"presentations");
    NSDictionary *plan=Recommend(@"先讨论需求，后面做原型",pool,@{},rules,@{});
    assert([plan[@"hold"] boolValue]&&[Instruction(plan[@"steps"],YES) containsString:@"等我确认"]);
    NSDictionary *never=@{@"worker":^NSDictionary *(NSDictionary *input){abort();}};
    verify(@"我的验证码是示例，请给我做PPT",never,@"");
    verify(@"生成一份PPT",@{@"mode":@"light",@"worker":never[@"worker"]},@"presentations");
    assert(!Matches(@"我需要做一个图标",pool,@{@"rules":@{@"imagegen":@"mute"}},rules).count);
    for(NSString *name in @[@"ui-ux-pro-max",@"make-interfaces-feel-better",@"skill-creator"])
        pool[name]=@{@"kind":@"技能",@"status":@"已注册",@"title":name};
    NSDictionary *light=@{@"mode":@"light"};
    verify(@"我觉得现在的命令中心和 skill 智能提示的ui 还不够优秀，不够优雅",light,@"impeccable,ui-ux-pro-max");
    verify(@"这个软件的外观看着真老气",light,@"impeccable,ui-ux-pro-max");
    verify(@"这套界面的层级看着太挤，视觉上总有点别扭",light,@"impeccable,ui-ux-pro-max");
    verify(@"不要做 PPT，先讨论需求",light,@"grill-me");
    verify(@"先不用做",never,@"");
    verify(@"给软件弄个小标志",light,@"imagegen");
    verify(@"把这批数字按月加总，再整理几页给老板讲",light,@"spreadsheets,presentations");
    verify(@"比如要做 PPT，现在帮我画图标",light,@"imagegen");
    verify(@"PPT 已经做完了，这次要做图标",light,@"imagegen");
    verify(@"API_KEY=example，先梳理需求",never,@"");
    verify(@"$grill-me 想做一个系统",never,@"");
    NSMutableString *middleText=[NSMutableString string];
    for(int n=0;n<220;n++)[middleText appendFormat:n==103?@"请帮我设计一个图标。":@"这里是第%d条参考信息。",n];
    verify(middleText,light,@"imagegen");
    __block int calls=0;
    NSDictionary *(^worker)(NSDictionary *)=^NSDictionary *(NSDictionary *request){
        if(request[@"deep"]){calls++;return @{@"deep":@[@"imagegen",@"unknown"]};}
        return @{};
    };
    verify(@"有件事情让我有点不太对劲",@{@"mode":@"smart",@"worker":worker,@"allow7B":@NO},@"");
    assert(calls==0);
    verify(@"有件事情让我有点不太对劲",@{@"mode":@"smart",@"worker":worker,@"allow7B":@YES},@"imagegen");
    assert(calls==1);
    verify(@"命令中心的 UI 不够优秀",@{@"mode":@"deep",@"worker":worker},@"impeccable,ui-ux-pro-max");
    assert(calls==1);
    assert([Instruction(@[@{@"id":@"namespace:grill-me"}],NO) isEqual:@"$grill-me "]);
    pool[@"other:imagegen"]=pool[@"imagegen"];
    verify(@"我要做一个图标",light,@"");
    for(NSDictionary *r in AllowedSkills(pool,@{}))if([r[@"id"] isEqual:@"other:imagegen"])
        assert([Instruction(@[r],NO) isEqual:@"$other:imagegen "]);
    printf("%lu workflow checks passed\n",(unsigned long)checks);
}}
