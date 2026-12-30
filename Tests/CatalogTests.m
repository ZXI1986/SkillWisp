#import "../Sources/Catalog.h"
static double now(void){return NSProcessInfo.processInfo.systemUptime;}
static void spin(double duration){
    NSDate *until=[NSDate dateWithTimeIntervalSinceNow:duration];
    while(until.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
}
int main(void){@autoreleasepool{
    NSString *root=[NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:@"build"];
    root=[root stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *dir=[root stringByAppendingPathComponent:@".agents/skills/fixture"];
    assert([NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]);
    Catalog *c=[Catalog new];
    c.script=[root stringByAppendingPathComponent:@"stub.py"];
    assert([@"import sys\nassert sys.argv[1:]==['sync']" writeToFile:c.script atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    c.roots=@[dir];
    __block NSInteger runs=0;
    c.onUpdate=^(BOOL ok){assert(ok);runs++;};
    [c start];
    for(int i=0;i<150&&!runs;i++)spin(.02);
    assert(runs&&[c.state isEqual:@"监听中"]);
    NSString *path=[dir stringByAppendingPathComponent:@"SKILL.md"];
    double t=now();NSInteger before=runs;
    for(int j=0;j<8;j++)assert([@"---\nname: fixture\ndescription: 测试技能\n---\n" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    for(int i=0;i<150&&runs==before;i++)spin(.02);
    printf("event to completion %.3fs\n",now()-t);
    assert(runs==before+1);
    assert(ProjectSkills([NSURL fileURLWithPath:root]).count==1);
    [c stop];before=runs;
    assert([@"invalid" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    spin(1.15);
    assert(runs==before&&[c.state isEqual:@"已暂停"]);
    assert(!ProjectSkills([NSURL fileURLWithPath:root]).count);
    [c start];spin(1.0);assert(runs>before);[c stop];
    puts("Watcher, batch, pause, resume and project scope OK");
}}
