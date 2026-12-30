#import "Catalog.h"
#import <CoreServices/CoreServices.h>
#import "Match.h"

@interface Catalog ()
- (void)changed;
@end
static void events(ConstFSEventStreamRef s,void *info,size_t count,void *paths,const FSEventStreamEventFlags flags[],const FSEventStreamEventId ids[]){
    Catalog *catalog=(__bridge Catalog *)info;
    [catalog changed];
}
@implementation Catalog {
    FSEventStreamRef stream;
    NSTimer *delay,*retry;
    NSTask *job;
    BOOL pending,watching;
    NSUInteger generation;
}
- (BOOL)paused{return !watching;}
- (void)publish:(NSString *)status{
    _state=status;
    if(_onStatus)_onStatus(status);
}
- (void)changed{
    if(!watching)return;
    [delay invalidate];
    delay=[NSTimer scheduledTimerWithTimeInterval:.65 repeats:NO block:^(NSTimer *timer){[self refresh];}];
}
- (void)finish:(BOOL)success token:(NSUInteger)token{
    if(token!=generation)return;
    job=nil;
    [self publish:!watching?@"已暂停":!stream?@"监听失败":success?@"监听中":@"同步异常"];
    if(_onUpdate)_onUpdate(success);
    if(pending){pending=NO;[self refresh];}
    else if(!success&&watching){
        retry=[NSTimer scheduledTimerWithTimeInterval:30 repeats:NO block:^(NSTimer *timer){[self refresh];}];
    }
}
- (void)refresh {
    [retry invalidate];retry=nil;
    [delay invalidate];delay=nil;
    if(job){pending=YES;return;}
    [self publish:@"正在同步"];
    NSUInteger token=generation;
    job=[NSTask new];job.executableURL=[NSURL fileURLWithPath:@"/usr/bin/python3"];
    job.arguments=@[@"-I",self.script,@"sync"];
    job.standardInput=NSFileHandle.fileHandleWithNullDevice;
    job.standardOutput=NSFileHandle.fileHandleWithNullDevice;
    job.standardError=NSFileHandle.fileHandleWithNullDevice;
    __weak Catalog *weak=self;
    job.terminationHandler=^(NSTask *t){
        dispatch_async(dispatch_get_main_queue(),^{[weak finish:t.terminationStatus==0 token:token];});
    };
    if(![job launchAndReturnError:nil])[self finish:NO token:token];
}
- (void)start{
    [self stop];watching=YES;
    NSMutableArray *paths=[self.roots mutableCopy];
    if(_project){
        for(NSString *name in @[@".agents/skills",@".codex/skills"]){
            NSString *path=[_project.path stringByAppendingPathComponent:name];
            if([path.stringByResolvingSymlinksInPath hasPrefix:[_project.path.stringByResolvingSymlinksInPath stringByAppendingString:@"/"]])
                [paths addObject:path];
        }
    }
    FSEventStreamContext context={0,(__bridge void*)self,NULL,NULL,NULL};
    stream=FSEventStreamCreate(NULL,events,&context,(__bridge CFArrayRef)paths,kFSEventStreamEventIdSinceNow,.25,
        kFSEventStreamCreateFlagFileEvents|kFSEventStreamCreateFlagNoDefer|kFSEventStreamCreateFlagWatchRoot);
    if(stream){
        FSEventStreamSetDispatchQueue(stream,dispatch_get_main_queue());
        if(!FSEventStreamStart(stream)){
            FSEventStreamInvalidate(stream);FSEventStreamRelease(stream);stream=NULL;
        }
    }
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(wake:) name:NSWorkspaceDidWakeNotification object:nil];
    [self refresh];
}
- (void)wake:(NSNotification *)note{if(watching)[self start];}
- (void)stop{
    watching=NO;pending=NO;generation++;
    [delay invalidate];delay=nil;[retry invalidate];retry=nil;
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
    if(stream){FSEventStreamStop(stream);FSEventStreamInvalidate(stream);FSEventStreamRelease(stream);stream=NULL;}
    if(job.running)[job terminate];job=nil;
    [self publish:@"已暂停"];
}
- (void)dealloc{_onStatus=nil;[self stop];}
@end

// Project skills are read only after an explicit directory selection. Keep them in memory.
NSDictionary *ProjectSkills(NSURL *folder){
    if(!folder)return @{};
    NSMutableDictionary *out=[NSMutableDictionary dictionary];
    NSString *root=folder.path.stringByResolvingSymlinksInPath;
    for(NSString *name in @[@".agents/skills",@".codex/skills"]){
        NSString *dir=[root stringByAppendingPathComponent:name];
        if(![dir.stringByResolvingSymlinksInPath isEqual:dir])continue;
        for(NSString *key in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]){
            if([key rangeOfString:@"^[A-Za-z0-9_.+-]{1,100}$" options:NSRegularExpressionSearch].location==NSNotFound)continue;
            NSString *file=[[dir stringByAppendingPathComponent:key] stringByAppendingPathComponent:@"SKILL.md"];
            if(![file.stringByResolvingSymlinksInPath isEqual:file])continue;
            NSDictionary *attr=[NSFileManager.defaultManager attributesOfItemAtPath:file error:nil];
            if(![attr.fileType isEqual:NSFileTypeRegular]||attr.fileSize>65536)continue;
            NSString *raw=[NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil];
            if(![raw hasPrefix:@"---\n"])continue;
            NSArray *parts=[raw componentsSeparatedByString:@"---\n"];
            if(parts.count<3)continue;
            NSString *desc=@"",*identifier=@"";
            for(NSString *line in [parts[1] componentsSeparatedByString:@"\n"]){
                if([line hasPrefix:@"description:"])desc=[line substringFromIndex:12];
                if([line hasPrefix:@"name:"])identifier=[[line substringFromIndex:5] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            }
            if(![identifier isEqual:key])continue;
            out[key]=@{@"id":key,@"title":key,@"desc":[desc substringToIndex:MIN(desc.length,180)],@"kind":@"技能",@"cat":@"当前项目",@"source":@"项目",@"status":@"待确认"};
        }
    }
    return out;
}
