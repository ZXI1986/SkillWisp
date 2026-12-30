#import "../Sources/Insertion.h"
#import "../Sources/Match.h"

int main(void){@autoreleasepool{
    NSDictionary *a=@{@"id":@"source:grill-me"},*b=@{@"id":@"prototype"},*c=@{@"id":@"impeccable"};
    NSString *text=@"我的草稿\n保留这一行 🦊\n";
    NSDictionary *first=PlanInsertion(text,nil,@[a],NO,nil,YES);
    assert([first[@"echo"] isEqual:[@"$grill-me " stringByAppendingString:text]]);
    NSDictionary *next=PlanInsertion(first[@"echo"],nil,@[b,c,c],NO,first,YES);
    assert([next[@"prefix"] hasPrefix:@"$grill-me $prototype $impeccable "]);
    assert([next[@"echo"] hasSuffix:text]);
    assert([next[@"replace"] isEqual:@"$grill-me "]);
    NSDictionary *remove=PlanInsertion(next[@"echo"],nil,@[b],NO,next,YES);
    assert([remove[@"prefix"] hasPrefix:@"$grill-me $impeccable "]);
    assert([PlanInsertion(first[@"echo"],nil,@[a],NO,first,YES)[@"echo"] isEqual:text]);
    assert([PlanInsertion(@"$grill-me 手写",nil,@[a],NO,nil,YES)[@"unchanged"] boolValue]);
    assert([PlanInsertion(@"$grill-me 已修改",nil,@[a],NO,first,YES)[@"unchanged"] boolValue]);
    assert([PlanInsertion(@"\n",@"选中原文",@[b],NO,nil,YES)[@"echo"] isEqual:@"$prototype 选中原文\n"]);
    assert([PlanInsertion(@"已有",@"选中原文",@[b],NO,nil,YES)[@"echo"] isEqual:@"$prototype 已有"]);
    assert([PlanInsertion(text,nil,@[a,b],YES,nil,NO)[@"prefix"] containsString:@"等我确认"]);
    assert(!PlanInsertion(@"",@"我的密码",@[a],NO,nil,NO));
    assert(!PlanInsertion(@"",nil,@[@{@"id":@"bad\nname"}],NO,nil,NO));
    NSDictionary *dup=@{@"id":@"another:prototype",@"ambiguous":@YES};
    assert([PlanInsertion(@"$prototype x",nil,@[dup],NO,nil,NO)[@"prefix"] isEqual:@"$another:prototype "]);
    puts("14 insertion checks passed");
}}
