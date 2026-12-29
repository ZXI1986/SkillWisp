#import "../Sources/Match.h"
int main(void){ @autoreleasepool {
 NSDictionary *rules=ReadJSON(@"Center/assets/intents.json");
 NSMutableDictionary *rows=[NSMutableDictionary dictionary];
 for(NSString *k in @[@"grill-me",@"prototype",@"impeccable",@"spreadsheets:Spreadsheets",@"pdf:pdf",@"x:diagnosing-bugs",@"presentations:Presentations",@"my-skill"]){
   rows[k]=@{@"kind":@"技能",@"title":[k isEqual:@"my-skill"]?@"合同审批":k,@"status":[k isEqual:@"grill-me"]?@"手动调用":@"已注册"};
 }
 NSString *question=@"我想做一个关于 Codex 管理的后台，你帮我想一想";
 NSArray *result=Matches(question,rows,@{},rules);
 assert(result.count==3 && [result[0][@"id"] isEqual:@"grill-me"]);
 assert([Matches(@"帮我分析 Excel 里的毛利",rows,@{},rules).firstObject[@"id"] hasPrefix:@"spreadsheets"]);
 assert(!Matches(@"好的，继续",rows,@{},rules).count);
 assert(!Matches(@"用 grill-me 梳理需求",rows,@{},rules).count);
 assert(!Matches(@"请使用技能「prototype」协助我。做个后台",rows,@{},rules).count);
 assert(!Matches(@"帮我合并 PDF",rows,@{@"rules":@{@"pdf:pdf":@"mute"}},rules).count);
 assert([Matches(@"合并 PDF",rows,@{},rules).firstObject[@"id"] isEqual:@"pdf:pdf"]);
 assert([Matches(@"整理成合同审批清单",rows,@{},rules).firstObject[@"id"] isEqual:@"my-skill"]);
 assert([Matches(@"帮忙看一下这个 bug",rows,@{},rules).firstObject[@"id"] isEqual:@"x:diagnosing-bugs"]);
 assert([Matches(@"汇报材料做成PPT",rows,@{},rules).firstObject[@"id"] isEqual:@"presentations:Presentations"]);
 rows[@"prototype"]=@{@"kind":@"技能",@"status":@"已停用"};
 assert(Matches(question,rows,@{},rules).count==2);
 puts("11 matcher checks passed");
} }
