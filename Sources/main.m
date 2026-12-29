#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#import <ApplicationServices/ApplicationServices.h>
#import "Panel.h"
#import "Match.h"

typedef AXUIElementRef AX;
static AX ax(id value){return (__bridge AX)value;}
static id get(id element,CFStringRef attribute){
    CFTypeRef v=NULL;
    if(element) AXUIElementCopyAttributeValue(ax(element),attribute,&v);
    return CFBridgingRelease(v);
}
static NSRect bounds(id item){
    id pos=get(item,kAXPositionAttribute),sz=get(item,kAXSizeAttribute);
    CGPoint pt={0};CGSize size={0};
    if(!pos||!sz||!AXValueGetValue((__bridge AXValueRef)pos,kAXValueCGPointType,&pt)||
       !AXValueGetValue((__bridge AXValueRef)sz,kAXValueCGSizeType,&size))return NSZeroRect;
    return (NSRect){pt,size};
}
static NSString *resource(NSString *name){
    return [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:name];
}
static NSString *store(NSString *name){
    return [[@"~/.codex/command-assistant" stringByExpandingTildeInPath] stringByAppendingPathComponent:name];
}
static BOOL trusted(void){return AXIsProcessTrusted();}
static BOOL target(NSRunningApplication *a){
    return [a.bundleIdentifier isEqual:@"com.openai.codex"] && a.active;
}
static void center(NSArray *args){
    NSTask *task=[NSTask new];
    task.executableURL=[NSURL fileURLWithPath:@"/usr/bin/python3"];
    task.arguments=[@[@"-I",resource(@"Center/scripts/assistant.py")] arrayByAddingObjectsFromArray:args];
    task.standardInput=NSFileHandle.fileHandleWithNullDevice;
    task.standardOutput=NSFileHandle.fileHandleWithNullDevice;
    task.standardError=NSFileHandle.fileHandleWithNullDevice;
    task.currentDirectoryURL=[NSURL fileURLWithPath:NSHomeDirectory()];
    [task launchAndReturnError:nil];
}
static NSString *mode(void) {
    NSString *m=ReadJSON(store(@"recommendation.json"))[@"mode"];
    return [@[@"light",@"deep"] containsObject:m]?m:@"smart";
}
// The worker has a fixed executable, isolated Python imports and no draft in argv.
static NSDictionary *localModel(NSDictionary *request,NSOperation *op){
    if(op.cancelled)return @{};
    NSTask *task=[NSTask new];
    NSPipe *input=[NSPipe pipe],*output=[NSPipe pipe];
    task.executableURL=[NSURL fileURLWithPath:@"/usr/bin/python3"];
    task.arguments=@[@"-I",resource(@"Center/scripts/deep.py")];
    task.standardInput=input;task.standardOutput=output;
    task.standardError=NSFileHandle.fileHandleWithNullDevice;
    if(![task launchAndReturnError:nil])return @{};
    NSData *data=[NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
    [input.fileHandleForWriting writeData:data error:nil];
    [input.fileHandleForWriting closeFile];
    NSTimeInterval until=NSProcessInfo.processInfo.systemUptime+(request[@"warm"]?65:request[@"deep"]?21:3.5);
    while(task.running){
        if(op.cancelled||NSProcessInfo.processInfo.systemUptime>until){[task terminate];return @{};}
        [NSThread sleepForTimeInterval:.02];
    }
    NSData *result=output.fileHandleForReading.readDataToEndOfFile;
    id value=[NSJSONSerialization JSONObjectWithData:result options:0 error:nil];
    return [value isKindOfClass:NSDictionary.class]?value:@{};
}
static NSUInteger windowMark(id window) {
    return [[get(window,kAXTitleAttribute) description] hash]^[[get(window,kAXDocumentAttribute) description] hash];
}


@interface App : NSObject<NSApplicationDelegate,NSMenuDelegate>
- (void)changed:(AX)element;
- (void)pick:(NSInteger)i;
@end
static void changed(AXObserverRef o,AX item,CFStringRef name,void *data){[(__bridge App *)data changed:item];}
static OSStatus hot(EventHandlerCallRef ref,EventRef event,void *ptr){
    EventHotKeyID key;
    if(GetEventParameter(event,kEventParamDirectObject,typeEventHotKeyID,NULL,sizeof(key),NULL,&key)!=noErr||key.signature!='SWis')return eventNotHandledErr;
    [(__bridge App *)ptr pick:key.id==1?0:-1];return noErr;
}
@implementation App {
    NSStatusItem *status;
    SuggestionPanel *panel;
    NSRunningApplication *owner;
    id application,editor,group;
    AXObserverRef observer;
    NSTimer *wait;
    NSOperationQueue *queue;
    NSDictionary *aliases,*examples,*project;
    id scope;
    NSArray *memory;
    BOOL priorHold;
    NSUInteger scopeMark,insertedLength,insertedHash;
    NSTimeInterval scopeTime;
    NSArray *choices,*lastIDs;
    NSString *draft;
    BOOL paused,keys,ignored,needsPermission;
    EventHotKeyRef tab,esc;
    EventHandlerRef handler;
    NSInteger epoch;
}
- (void)unhook {
    if(tab){UnregisterEventHotKey(tab);tab=NULL;}
    if(esc){UnregisterEventHotKey(esc);esc=NULL;}
}
- (void)hide:(BOOL)immediate {
    [queue cancelAllOperations];[self unhook];[wait invalidate];wait=nil;draft=nil;choices=nil;epoch++;
    [panel dismiss:immediate];
}
- (void)detach {
    if(observer){
        if(editor)AXObserverRemoveNotification(observer,ax(editor),kAXValueChangedNotification);
        CFRunLoopRemoveSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),kCFRunLoopCommonModes);
        CFRelease(observer);observer=NULL;
    }
    [self hide:YES];editor=nil;group=nil;ignored=NO;lastIDs=nil;
}
- (BOOL)focused{
    return !paused && editor && target(owner) && [get(application,kAXFocusedUIElementAttribute) isEqual:editor] &&
        [get(editor,kAXWindowAttribute) isEqual:get(application,kAXFocusedWindowAttribute)] &&
        [get(editor,kAXParentAttribute) isEqual:group] && [get(editor,kAXFocusedAttribute) boolValue];
}
- (BOOL)isComposer:(id)f {
    if(![get(f,kAXRoleAttribute) isEqual:@"AXTextArea"]||[get(f,kAXSubroleAttribute) isEqual:@"AXSecureTextField"])return NO;
    if(![get(f,CFSTR("AXDOMClassList")) containsObject:@"ProseMirror"])return NO;
    id par=get(f,kAXParentAttribute);
    NSRect rect=bounds(par),edit=bounds(f);
    if(edit.size.width<220 || rect.size.width<264 || rect.size.height<=edit.size.height)return NO;
    NSInteger buttons=0;
    for(id child in get(par,kAXChildrenAttribute)){
        if([@[@"AXButton",@"AXPopUpButton"] containsObject:get(child,kAXRoleAttribute)])buttons++;
    }
    return buttons>=2;
}
- (void)tick {
    NSRunningApplication *front=NSWorkspace.sharedWorkspace.frontmostApplication;
    if(scope&&NSProcessInfo.processInfo.systemUptime-scopeTime>1800)[self clearContext:nil];
    BOOL denied=!trusted();
    if(denied!=needsPermission){
        needsPermission=denied;
        NSString *label=denied?@"SkillWisp · 请开启辅助功能":@"SkillWisp · 技能建议";
        status.button.toolTip=label;
        status.button.image=[NSImage imageWithSystemSymbolName:denied?@"lock.trianglebadge.exclamation":@"sparkles.rectangle.stack" accessibilityDescription:label]?:[NSImage imageWithSystemSymbolName:denied?@"lock":@"sparkles" accessibilityDescription:label];
    }
    if(paused || !target(front) || denied){
        if(editor||application){[self detach];owner=nil;application=nil;}return;
    }
    if(!owner || owner.processIdentifier!=front.processIdentifier || owner.terminated){
        [self detach];owner=front;
        application=CFBridgingRelease(AXUIElementCreateApplication(front.processIdentifier));
        AXUIElementSetMessagingTimeout(ax(application),.15);
    }
    id f=get(application,kAXFocusedUIElementAttribute);
    if(editor&&[editor isEqual:f]){
        if(choices){
            NSRect r=bounds(group);
            if(NSIsEmptyRect(r)||![self focused])[self hide:YES];else [panel follow:r];
        }
        return;
    }
    if(editor)[self detach];
    if(![self isComposer:f])return;
    editor=f;group=get(f,kAXParentAttribute);
    if(AXObserverCreate(front.processIdentifier,changed,&observer)!=kAXErrorSuccess ||
       AXObserverAddNotification(observer,ax(f),kAXValueChangedNotification,(__bridge void*)self)!=kAXErrorSuccess){
        [self detach];return;
    }
    CFRunLoopAddSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),kCFRunLoopCommonModes);
}
- (void)changed:(AX)element {
    if(![(__bridge id)element isEqual:editor]||paused)return;
    [self hide:NO];
    if(!target(owner))return;
    if([get(editor,kAXNumberOfCharactersAttribute) integerValue]<=1){lastIDs=nil;ignored=NO;insertedLength=0;return;}
    if(ignored)return;
    wait=[NSTimer scheduledTimerWithTimeInterval:.8 repeats:NO block:^(NSTimer *t){[self suggest];}];
}
- (void)clearContext:(id)sender {
    insertedLength=0;insertedHash=0;memory=nil;scope=nil;project=nil;scopeMark=0;priorHold=NO;
    if(sender){[self hide:YES];lastIDs=nil;}
}
- (void)bindContext {
    if(!editor)return;
    id win=get(editor,kAXWindowAttribute);
    NSUInteger mark=windowMark(win);
    if(![scope isEqual:editor]||scopeMark!=mark||NSProcessInfo.processInfo.systemUptime-scopeTime>1800){
        [self clearContext:nil];scope=editor;scopeMark=mark;
    }
    scopeTime=NSProcessInfo.processInfo.systemUptime;
}
- (void)selectProject:(id)sender{
    if(!editor)return;
    [self bindContext];
    NSOpenPanel *picker=NSOpenPanel.openPanel;
    picker.canChooseDirectories=YES;picker.canChooseFiles=NO;picker.allowsMultipleSelection=NO;
    picker.prompt=@"允许本次读取";
    picker.message=@"仅检查所选目录的项目清单、AGENTS.md、README.md 和 DECISIONS.md（每份最多 64 KB）。只在内存保留技术和偏好标签。";
    if([picker runModal]==NSModalResponseOK){
        project=ProjectHints(picker.URL);scopeTime=NSProcessInfo.processInfo.systemUptime;
    }
}
- (void)suggest {
    if(![self focused]||![self isComposer:editor])return;
    NSInteger length=[get(editor,kAXNumberOfCharactersAttribute) integerValue];
    if(length<2||length>65537)return;
    NSString *value=get(editor,kAXValueAttribute);
    if(![value isKindOfClass:NSString.class]||value.length>65536)return;
    [self bindContext];
    NSString *query=value;
    if(insertedLength&&value.length>=insertedLength&&
       [value substringToIndex:insertedLength].hash==insertedHash){
        query=[value substringFromIndex:insertedLength];
        if(query.length<2)return;
    }
    NSInteger token=epoch;
    NSDictionary *rules=aliases;
    NSString *setting=mode();
    NSDictionary *state=@{@"mode":setting,@"project":project?:@{},@"prior":memory?:@[],
        @"hold":@(priorHold),@"examples":examples,@"flows":ReadFlows(store(@"workflows.json"))};
    NSDictionary *rows=ReadJSON(store(@"inventory.json"))[@"rows"];
    NSDictionary *preferences=ReadJSON(store(@"preferences.json"));
    NSBlockOperation *op=[NSBlockOperation new];
    __weak NSBlockOperation *weakOp=op;
    [op addExecutionBlock:^{
        NSOperation *job=weakOp;
        if(!job||job.cancelled)return;
        NSMutableDictionary *ctx=state.mutableCopy;
        ctx[@"worker"]=^NSDictionary *(NSDictionary *req){
            if(job.cancelled||![mode() isEqual:setting])return @{};
            if(!req[@"deep"]&&![NSFileManager.defaultManager fileExistsAtPath:store(@"skillwisp-vectors.json")])return @{};
            return localModel(req,job);
        };
        NSDictionary *plan=Recommend(query,rows,preferences,rules,ctx);
        if(job.cancelled)return;
        dispatch_async(dispatch_get_main_queue(),^{
            if(self->epoch!=token||![self focused]||![mode() isEqual:setting]||
               ![value isEqual:get(self->editor,kAXValueAttribute)]||
               self->scopeMark!=windowMark(get(self->editor,kAXWindowAttribute)))return;
            [self displayPlan:plan value:value];
        });
    }];
    [queue addOperation:op];
}
- (void)displayPlan:(NSDictionary *)plan value:(NSString *)value {
    NSArray *found=plan[@"steps"];
    if(!found.count||![self focused])return;
    if(memory.count&&![plan[@"resume"] boolValue]){
        NSArray *ids=[found valueForKey:@"id"];
        if(![[NSSet setWithArray:memory] intersectsSet:[NSSet setWithArray:ids]]){
            memory=nil;priorHold=NO;
        }
    }
    NSRect rect=bounds(group);if(NSIsEmptyRect(rect))return;
    draft=[value copy];choices=found;
    panel.discussion=[plan[@"hold"] boolValue];panel.expanded=NO;
    panel.source=[plan[@"resume"] boolValue]?@"接续上次选择":[plan[@"deep"] boolValue]?@"本机深度分析":[plan[@"project"] boolValue]?@"结合项目偏好":@"点选加入草稿";
    if(keys&&handler){
        RegisterEventHotKey(kVK_Tab,0,(EventHotKeyID){'SWis',1},GetApplicationEventTarget(),0,&tab);
        RegisterEventHotKey(kVK_Escape,0,(EventHotKeyID){'SWis',2},GetApplicationEventTarget(),0,&esc);
        if(!tab||!esc)[self unhook];
    }
    [panel present:found anchor:rect shortcuts:tab!=NULL];
    NSArray *ids=[found valueForKey:@"id"];
    if(![ids isEqual:lastIDs]){
        lastIDs=ids;center([@[@"event",@"suggest"] arrayByAddingObjectsFromArray:ids]);
    }
    NSInteger token=epoch;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,20*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        if(self->epoch==token)[self hide:NO];
    });
}
- (void)pick:(NSInteger)i {
    if(![self focused]||![scope isEqual:editor]||scopeMark!=windowMark(get(editor,kAXWindowAttribute))){[self hide:YES];return;}
    if(i==-3){
        panel.expanded=!panel.expanded;
        [panel present:choices anchor:bounds(group) shortcuts:tab!=NULL];return;
    }
    if(i==-1){ignored=YES;[self hide:NO];return;}
    if(!choices.count||i>=(NSInteger)choices.count||i< -2||(panel.discussion&&i>0))return;
    NSString *before=draft;
    if(![get(editor,kAXValueAttribute) isEqual:before]||![self isComposer:editor]){[self hide:YES];return;}
    NSArray *selected=i==-2?choices:@[choices[i]];
    NSArray *pending=[choices subarrayWithRange:NSMakeRange(MAX(i,0),choices.count-MAX(i,0))];
    BOOL hold=panel.discussion;
    NSString *line=[before hasSuffix:@"\n"]?[before substringToIndex:before.length-1]:before;
    NSString *prefix=Instruction(selected,hold);

    // Never flatten rich text, partial selections or multiline drafts.
    BOOL complex=([line rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location!=NSNotFound||
        [line rangeOfString:@"[$@#\\uFFFC]|\\]\\(" options:NSRegularExpressionSearch].location!=NSNotFound);
    id sel=get(editor,kAXSelectedTextRangeAttribute);CFRange range;
    if(!sel||!AXValueGetValue((__bridge AXValueRef)sel,kAXValueCFRangeType,&range)||range.length)complex=YES;
    [self hide:NO];
    if(complex){
        NSAlert *alert=[NSAlert new];alert.messageText=@"保留原草稿";
        alert.informativeText=@"检测到多行、选区或特殊格式。可以只复制技能提示词，再自行粘贴。";
        [alert addButtonWithTitle:@"复制提示词"];[alert addButtonWithTitle:@"取消"];
        if([alert runModal]==NSAlertFirstButtonReturn){
            [NSPasteboard.generalPasteboard clearContents];[NSPasteboard.generalPasteboard setString:prefix forType:NSPasteboardTypeString];
        }return;
    }
    if(![self focused]||![get(editor,kAXValueAttribute) isEqual:before])return;
    NSString *updated=[prefix stringByAppendingString:line];
    AXError error=AXUIElementSetAttributeValue(ax(editor),kAXValueAttribute,(__bridge CFStringRef)updated);
    if(error!=kAXErrorSuccess){NSBeep();return;}
    // The editor may acknowledge AX writes before the updated value is readable.
    // Verify an exact echo on a later run loop turn, without repeating the write.
    id originalEditor=editor;
    NSUInteger mark=scopeMark;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,160*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        if(![self focused]||![self->editor isEqual:originalEditor]||
           windowMark(get(originalEditor,kAXWindowAttribute))!=mark)return;
        NSString *echo=get(originalEditor,kAXValueAttribute);
        if(![echo isEqual:updated]&&![echo isEqual:[updated stringByAppendingString:@"\n"]])return;
        [self bindContext];
        self->insertedLength=updated.length;self->insertedHash=updated.hash;
        self->memory=[pending valueForKey:@"id"];self->priorHold=hold;
        center([@[@"event",@"accept"] arrayByAddingObjectsFromArray:[selected valueForKey:@"id"]]);
    });
}
- (void)activation:(NSNotification *)note {
    if(!target(NSWorkspace.sharedWorkspace.frontmostApplication)){[self detach];owner=nil;application=nil;}
    else [self tick];
}
- (void)toggle:(id)sender {
    [self clearContext:nil];paused=!paused;[NSUserDefaults.standardUserDefaults setBool:paused forKey:@"Paused"];[self detach];[self tick];
}
- (void)keyboard:(id)sender {
    keys=!keys;[NSUserDefaults.standardUserDefaults setBool:keys forKey:@"Hotkeys"];[self hide:NO];
}
- (void)authorize:(id)sender {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];
}
- (void)openCenter:(id)sender {center(@[@"open"]);}
- (void)refresh:(id)sender {center(@[@"refresh"]);}
- (void)menuNeedsUpdate:(NSMenu *)menu{
    [menu removeAllItems];
    NSString *label=!trusted()?@"等待辅助功能授权":paused?@"已暂停":editor?@"已连接输入框":@"等待 Codex 输入";
    [menu addItemWithTitle:[@"SkillWisp  ·  " stringByAppendingString:label] action:nil keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    if(!trusted())[menu addItemWithTitle:@"打开辅助功能设置…" action:@selector(authorize:) keyEquivalent:@""];
    NSString *level=[@{@"smart":@"智能 · 本地语义",@"light":@"轻量 · 规则优先",@"deep":@"深度 · 本机 Ollama"} objectForKey:mode()];
    [menu addItemWithTitle:level action:nil keyEquivalent:@""];
    if(editor){
        [self bindContext];
        [menu addItemWithTitle:project?@"重新选择项目…":@"为此输入框选择项目…" action:@selector(selectProject:) keyEquivalent:@""];
        if(memory||project)[menu addItemWithTitle:@"清除步骤和项目上下文" action:@selector(clearContext:) keyEquivalent:@""];
    }
    [menu addItemWithTitle:@"打开命令中心" action:@selector(openCenter:) keyEquivalent:@"o"];
    [menu addItemWithTitle:@"刷新技能目录" action:@selector(refresh:) keyEquivalent:@"r"];
    [menu addItemWithTitle:paused?@"恢复推荐":@"暂停推荐" action:@selector(toggle:) keyEquivalent:@"p"];
    NSMenuItem *k=[menu addItemWithTitle:@"浮条出现时启用 Tab 和 Esc" action:@selector(keyboard:) keyEquivalent:@""];
    k.state=keys?NSControlStateValueOn:NSControlStateValueOff;
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"退出 SkillWisp" action:@selector(terminate:) keyEquivalent:@"q"];
    for(NSMenuItem *m in menu.itemArray)if(m.action&&m.action!=@selector(terminate:))m.target=self;
}
- (void)applicationDidFinishLaunching:(NSNotification *)n{
    paused=[NSUserDefaults.standardUserDefaults boolForKey:@"Paused"];
    keys=[NSUserDefaults.standardUserDefaults boolForKey:@"Hotkeys"];
    status=[NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    needsPermission=trusted(); // Force the initial icon update on the first tick.
    NSMenu *menu=[NSMenu new];menu.delegate=self;status.menu=menu;
    panel=[SuggestionPanel new];__weak App *weak=self;panel.choose=^(NSInteger i){[weak pick:i];};
    queue=[NSOperationQueue new];queue.maxConcurrentOperationCount=1;
    examples=ReadJSON(resource(@"Center/assets/examples.json"));
    if(![mode() isEqual:@"light"])dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        localModel(@{@"warm":@YES},nil);
    });
    aliases=ReadJSON(resource(@"Center/assets/intents.json"));
    EventTypeSpec type={kEventClassKeyboard,kEventHotKeyPressed};
    InstallApplicationEventHandler(hot,1,&type,(__bridge void*)self,&handler);
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(activation:) name:NSWorkspaceDidActivateApplicationNotification object:nil];
    [NSTimer scheduledTimerWithTimeInterval:.32 repeats:YES block:^(NSTimer *t){[self tick];}];
    [self refresh:nil];
    if(!trusted()){
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge NSString*)kAXTrustedCheckOptionPrompt:@YES});
    }
    [self tick];
}
- (void)applicationWillTerminate:(NSNotification *)note{[self detach];}
@end
int main(int argc,const char **argv){
    @autoreleasepool{
        [NSApplication sharedApplication];[NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        static App *app;app=[App new];NSApp.delegate=app;[NSApp run];
        return 0;
    }
}
