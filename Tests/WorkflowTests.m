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
    printf("%lu workflow checks passed\n",(unsigned long)checks);
}}
