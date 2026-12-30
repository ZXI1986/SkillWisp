#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#import <ApplicationServices/ApplicationServices.h>
#import <ServiceManagement/ServiceManagement.h>
#import <UserNotifications/UserNotifications.h>
#import "Panel.h"
#import "Palette.h"
#import "Insertion.h"
#import "Catalog.h"
#import "Library.h"
#import "Match.h"
#import "HostAdapters.h"
#import "skiiil_core.h"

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
static id takeFFIJSON(char *raw){
    if(!raw)return nil;
    NSData *data=[NSData dataWithBytes:raw length:strlen(raw)];
    skiiil_string_free(raw);
    return [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
}
static NSString *encodeJSON(id obj){
    if(!obj)return @"{}";
    NSData *data=[NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
    return data?[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding]:@"{}";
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
static NSDictionary *commandResult(NSArray *args){
    NSTask *task=[NSTask new];NSPipe *out=[NSPipe pipe];
    task.executableURL=[NSURL fileURLWithPath:@"/usr/bin/python3"];
    task.arguments=[@[@"-I",resource(@"Center/scripts/assistant.py")] arrayByAddingObjectsFromArray:args];
    task.standardInput=NSFileHandle.fileHandleWithNullDevice;
    task.standardError=NSFileHandle.fileHandleWithNullDevice;
    task.standardOutput=out;
    if(![task launchAndReturnError:nil])return nil;
    NSData *data=out.fileHandleForReading.readDataToEndOfFile;
    [task waitUntilExit];
    if(task.terminationStatus!=0)return nil;
    if(![args.firstObject isEqual:@"native"])return @{};
    id object=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [object isKindOfClass:NSDictionary.class]?object:nil;
}
static NSUInteger windowMark(id window) {
    return [[get(window,kAXTitleAttribute) description] hash]^[[get(window,kAXDocumentAttribute) description] hash];
}
static NSString *windowKeyFor(id window, id editor) {
    return [NSString stringWithFormat:@"%lu-%lu", (unsigned long)windowMark(window), (unsigned long)[editor hash]];
}

@interface App : NSObject<NSApplicationDelegate,NSMenuDelegate>
- (void)changed:(AX)element;
- (void)pick:(NSInteger)i;
- (void)composerSelectionChanged:(AX)element;
- (void)invoke;
@end

static void axCallback(AXObserverRef o,AX item,CFStringRef name,void *data){
    App *app=(__bridge App *)data;
    if(CFEqual(name,kAXSelectedTextChangedNotification))[app composerSelectionChanged:item];
    else [app changed:item];
}
static OSStatus hot(EventHandlerCallRef ref,EventRef event,void *ptr){
    EventHotKeyID key;
    if(GetEventParameter(event,kEventParamDirectObject,typeEventHotKeyID,NULL,sizeof(key),NULL,&key)!=noErr||key.signature!='SWis')return eventNotHandledErr;
    if(key.id==3)[(__bridge App *)ptr invoke];else [(__bridge App *)ptr pick:key.id==1?0:-1];return noErr;
}

@implementation App {
    SkiiilHandle *core;
    NSStatusItem *status;
    SkillLibrary *library;
    NSDictionary *libraryTarget;
    NSOperationQueue *backend;
    NSInteger snapshotGeneration;
    BOOL lastConflict;
    NSString *lastReason,*lastTrigger,*lastLatency,*modelStatus,*composerDiag;
    NSDictionary *hostCounts;
    NSMutableArray *diagnosticLog;

    Catalog *catalog;
    NSDictionary *localRows;
    NSUInteger knownCount;

    SuggestionPanel *panel;
    NSRunningApplication *owner;
    NSDictionary *activeHost;
    id application,editor,group;
    AXObserverRef observer;
    NSTimer *wait,*selectionTimer;
    NSOperationQueue *queue;
    NSArray *choices,*lastIDs;
    NSString *draft,*activeSelection;
    BOOL paused,keys,needsPermission,writing;
    EventHotKeyRef tab,esc,shortcut;
    EventHandlerRef handler;
    NSInteger epoch,observedLength;
    Palette *palette;
    Capsule *bubble;
    NSString *keyName;
    NSDictionary *configuration;
    NSTimeInterval activity,nextCheck;
    BOOL conflict;
    id originWindow,originField;
    NSUInteger originMark;
    NSString *original,*originHostId,*originWindowKey;
    NSMutableArray *panelBatch;
}

- (NSDictionary *)resolveHostForApp:(NSRunningApplication *)app {
    if(!core||!app||!app.active||!app.bundleIdentifier.length)return nil;
    id res=takeFFIJSON(skiiil_resolve_mac_bundle(core,app.bundleIdentifier.UTF8String));
    return [res isKindOfClass:NSDictionary.class]?res:nil;
}
- (BOOL)isTargetActive:(NSRunningApplication *)app {
    return app && app.active && !app.terminated && [self resolveHostForApp:app]!=nil;
}
- (NSString *)currentHostId {
    return activeHost[@"id"]?:@"codex";
}
- (NSString *)currentHostName {
    return activeHost[@"display_name"]?:@"智能体";
}
- (void)unhook {
    if(tab){UnregisterEventHotKey(tab);tab=NULL;}
    if(esc){UnregisterEventHotKey(esc);esc=NULL;}
}
- (void)hide:(BOOL)immediate {
    [queue cancelAllOperations];[self unhook];[wait invalidate];wait=nil;
    [selectionTimer invalidate];selectionTimer=nil;
    draft=nil;activeSelection=nil;choices=nil;epoch++;
    panelBatch=nil;panel.batch=@[];[panel dismiss:immediate];[bubble dismiss];
    if(palette.visible)[palette finish];
}
- (void)detach {
    if(shortcut){UnregisterEventHotKey(shortcut);shortcut=NULL;}
    keyName=nil;conflict=NO;
    if(observer){
        if(editor){
            AXObserverRemoveNotification(observer,ax(editor),kAXValueChangedNotification);
            AXObserverRemoveNotification(observer,ax(editor),kAXSelectedTextChangedNotification);
        }
        CFRunLoopRemoveSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),kCFRunLoopCommonModes);
        CFRelease(observer);observer=NULL;
    }
    [self hide:YES];
    editor=nil;group=nil;lastIDs=nil;
}
- (BOOL)focused {
    if(paused||!editor||!owner||!owner.active||owner.terminated||!activeHost)return NO;
    id f=get(application,kAXFocusedUIElementAttribute);
    if(![f isEqual:editor])return NO;
    id win=get(editor,kAXWindowAttribute),fwin=get(application,kAXFocusedWindowAttribute);
    if(win&&fwin&&![win isEqual:fwin])return NO;
    return [get(editor,kAXFocusedAttribute) boolValue];
}
- (void)tick {
    NSRunningApplication *front=NSWorkspace.sharedWorkspace.frontmostApplication;
    if(libraryTarget&&(NSProcessInfo.processInfo.systemUptime-[libraryTarget[@"time"] doubleValue]>300||
        (![self isTargetActive:front]&&![front.bundleIdentifier isEqual:NSBundle.mainBundle.bundleIdentifier])))libraryTarget=nil;
    BOOL denied=!trusted();
    if(denied!=needsPermission){
        needsPermission=denied;
        NSString *label=denied?@"skiiil · 请开启辅助功能":@"skiiil · 多宿主技能建议";
        status.button.toolTip=label;
        status.button.image=denied?[NSImage imageWithSystemSymbolName:@"lock.trianglebadge.exclamation" accessibilityDescription:label]?:[NSImage imageWithSystemSymbolName:@"lock" accessibilityDescription:label]:MenuMark();
    }
    NSDictionary *matchedHost=denied||paused?nil:[self resolveHostForApp:front];
    if(!matchedHost){
        if(denied){libraryTarget=nil;composerDiag=nil;}
        if(editor||application){[self detach];owner=nil;application=nil;activeHost=nil;}
        return;
    }
    // 切换到另一个已启用的白名单智能体进程：无缝切换监听，不清空其他宿主的 Rust Core 独立会话！
    if(!owner||owner.processIdentifier!=front.processIdentifier||owner.terminated||![activeHost[@"id"] isEqual:matchedHost[@"id"]]){
        [self detach];
        owner=front;
        activeHost=matchedHost;
        application=CFBridgingRelease(AXUIElementCreateApplication(front.processIdentifier));
        AXUIElementSetMessagingTimeout(ax(application),.20);
        HostEnableAccessibility(ax(application));
    }
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if(now>=nextCheck){
        nextCheck=now+.6;
        NSDictionary *cfg=ReadJSON(store(@"recommendation.json"));
        if(![configuration isEqual:cfg]){
            [self hide:YES];configuration=cfg;[self applyAppearance];
            if(core)skiiil_reload_config(core);
        }
    }
    if(palette.visible){
        if(![originWindow isEqual:get(application,kAXFocusedWindowAttribute)]||originMark!=windowMark(originWindow))[palette finish];
        return;
    }
    if(Hovering(panel)||Hovering(bubble))activity=now;
    if((choices||bubble.visible)&&now-activity>10)[self hide:NO];

    id f=get(application,kAXFocusedUIElementAttribute);
    if(editor&&[editor isEqual:f]){
        [self bindShortcut];
        NSNumber *count=get(editor,kAXNumberOfCharactersAttribute);
        if(count&&count.integerValue!=observedLength){
            observedLength=count.integerValue;
            if(!wait.valid)[self changed:ax(editor)];
        }
        if(choices){
            NSRect r=bounds(group);
            if(NSIsEmptyRect(r)||![self focused])[self hide:YES];else [panel follow:r];
        }
        return;
    }

    // 焦点离开主对话输入框：立刻解绑快捷键与 AXObserver（严守“非主输入框零监听”红线）
    if(editor){[self detach];}
    id matchedContainer=nil;
    NSString *diag=nil;
    if(!HostMatchComposer(f,activeHost,&matchedContainer,&diag)){
        if(diag.length)composerDiag=diag;
        return;
    }
    editor=f;
    group=matchedContainer;
    composerDiag=diag;
    observedLength=[get(editor,kAXNumberOfCharactersAttribute) integerValue];
    if(AXObserverCreate(front.processIdentifier,axCallback,&observer)==kAXErrorSuccess){
        // 仅对已验证的主对话输入框控件本身挂载文本变更与输入框内划词通知
        AXObserverAddNotification(observer,ax(editor),kAXValueChangedNotification,(__bridge void*)self);
        AXObserverAddNotification(observer,ax(editor),kAXSelectedTextChangedNotification,(__bridge void*)self);
        CFRunLoopAddSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),kCFRunLoopCommonModes);
    }
    [self bindShortcut];
}
- (void)changed:(AX)element {
    if(![(__bridge id)element isEqual:editor]||paused||writing)return;
    [self hide:NO];
    if(!owner||!owner.active)return;
    NSNumber *count=get(editor,kAXNumberOfCharactersAttribute);
    if(count)observedLength=count.integerValue;
    wait=[NSTimer scheduledTimerWithTimeInterval:MAX(.4,MIN(1.2,([configuration[@"delay"] doubleValue]?:600)/1000)) repeats:NO block:^(NSTimer *t){[self suggestDraft];}];
}
- (void)composerSelectionChanged:(AX)element {
    // 严格校验：仅允许来自当前已连接的主对话输入框控件内部的选区变动
    if(![(__bridge id)element isEqual:editor]||paused||writing||palette.visible||![self focused])return;
    [selectionTimer invalidate];
    selectionTimer=[NSTimer scheduledTimerWithTimeInterval:.22 repeats:NO block:^(NSTimer *t){
        if(self->paused||self->writing||self->palette.visible||![self focused])return;
        CFRange r={0};
        if(!ReadSelectionRange(self->editor,&r)||r.length<2||r.length>4096)return;
        NSString *sel=get(self->editor,kAXSelectedTextAttribute);
        if(![sel isKindOfClass:NSString.class])return;
        NSString *trimmed=[sel stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(trimmed.length<2||trimmed.length>4096||Sensitive(trimmed))return;
        NSString *fullDraft=get(self->editor,kAXValueAttribute);
        if(![fullDraft isKindOfClass:NSString.class]||fullDraft.length>65536)return;
        if([trimmed isEqual:self->activeSelection]&&self->choices.count)return;
        [self->wait invalidate];self->wait=nil;
        self->activeSelection=trimmed;
        [self analyze:fullDraft selection:trimmed trigger:@"composer_selection"];
    }];
}
- (void)suggestDraft {
    if(![self focused]||!editor)return;
    // 中文输入法拼音预编辑（下划线未上屏）期间暂不抢弹浮条，等选字上屏后再从容提示
    id marked=get(editor,CFSTR("AXMarkedTextRange"));
    if(marked&&CFGetTypeID((__bridge CFTypeRef)marked)==AXValueGetTypeID()){
        CFRange mr={0,0};
        if(AXValueGetValue((__bridge AXValueRef)marked,kAXValueCFRangeType,&mr)&&mr.length>0){
            wait=[NSTimer scheduledTimerWithTimeInterval:.45 repeats:NO block:^(NSTimer *t){[self suggestDraft];}];
            return;
        }
    }
    NSNumber *count=get(editor,kAXNumberOfCharactersAttribute);
    if(!count)return;
    observedLength=count.integerValue;
    if(observedLength<=1){lastIDs=nil;return;}
    if(observedLength>65537){[self record:@"输入过长"];return;}
    // 若用户当前正在主输入框内划词选中，优先交由划词推荐处理
    CFRange r={0};
    if(ReadSelectionRange(editor,&r)&&r.length>=2)return;
    NSString *value=get(editor,kAXValueAttribute);
    if(![value isKindOfClass:NSString.class]||value.length>65536)return;
    [self analyze:value selection:nil trigger:@"draft_pause"];
}
- (void)bindShortcut {
    NSString *name=configuration[@"shortcut"]?:@"option";
    if([keyName isEqual:name]&&shortcut!=NULL)return;
    if(shortcut){UnregisterEventHotKey(shortcut);shortcut=NULL;}
    keyName=name;conflict=NO;
    if([name isEqual:@"off"]){lastConflict=NO;return;}
    UInt32 modifiers=optionKey|([name isEqual:@"shift"]?shiftKey:[name isEqual:@"control"]?controlKey:0);
    conflict=!handler||RegisterEventHotKey(kVK_Space,modifiers,(EventHotKeyID){'SWis',3},GetApplicationEventTarget(),0,&shortcut)!=noErr;
    lastConflict=conflict;
}
- (void)armDismiss {
    activity=NSProcessInfo.processInfo.systemUptime;
    if(handler&&!esc)RegisterEventHotKey(kVK_Escape,0,(EventHotKeyID){'SWis',2},GetApplicationEventTarget(),0,&esc);
}
- (void)analyze:(NSString *)value selection:(NSString *)selection trigger:(NSString *)trigger {
    if(!core||!activeHost||!editor)return;
    NSInteger token=++epoch;
    BOOL manual=[trigger isEqual:@"manual_search"];
    BOOL fromSel=[trigger isEqual:@"composer_selection"];
    lastTrigger=fromSel?@"输入框划词":manual?@"主动搜索":@"输入停顿";
    NSTimeInterval started=NSProcessInfo.processInfo.systemUptime;
    if(Sensitive(value)||(selection.length&&Sensitive(selection))){[self record:@"敏感内容已跳过"];return;}

    NSString *hostId=[self currentHostId];
    id win=get(editor,kAXWindowAttribute);
    NSString *wkey=windowKeyFor(win,editor);
    NSMutableDictionary *payload=[@{
        @"host_id":hostId,
        @"window_key":wkey,
        @"draft":value?:@"",
        @"trigger":trigger
    } mutableCopy];
    if(selection.length)payload[@"selection_text"]=selection;
    NSString *reqJSON=encodeJSON(payload);

    NSBlockOperation *op=[NSBlockOperation new];
    __weak NSBlockOperation *weakOp=op;
    [op addExecutionBlock:^{
        NSOperation *job=weakOp;
        if(!job||job.cancelled||!self->core)return;
        id parsed=takeFFIJSON(skiiil_recommend(self->core,reqJSON.UTF8String));
        if(job.cancelled||![parsed isKindOfClass:NSDictionary.class])return;
        NSDictionary *plan=parsed;
        dispatch_async(dispatch_get_main_queue(),^{
            if(self->epoch!=token||!trusted())return;
            self->lastLatency=[NSString stringWithFormat:@"%.0f ms",(NSProcessInfo.processInfo.systemUptime-started)*1000];
            NSArray *steps=plan[@"steps"];
            [self record:[NSString stringWithFormat:@"%@ · %@",[self currentHostName],
                steps.count?[NSString stringWithFormat:@"匹配 %ld 项",(long)steps.count]:@"未找到明确匹配"]];
            if(manual){
                if(self->palette.visible&&[self->originWindow isEqual:get(self->application,kAXFocusedWindowAttribute)]&&
                   self->originMark==windowMark(self->originWindow))[self->palette showPlan:plan];
                return;
            }
            if(![self focused]||![value isEqual:get(self->editor,kAXValueAttribute)])return;
            if(!steps.count)return;
            [self displayPlan:plan value:value];
        });
    }];
    [queue addOperation:op];
}
- (void)displayPlan:(NSDictionary *)plan value:(NSString *)value {
    NSArray *found=plan[@"steps"];
    if(!found.count||writing||![self focused])return;
    NSRect rect=bounds(group);if(NSIsEmptyRect(rect))return;
    draft=[value copy];choices=found;panel.limit=[configuration[@"limit"] integerValue]?:3;
    panel.discussion=[plan[@"hold"] boolValue];panel.expanded=NO;
    BOOL usedSel=[plan[@"used_selection"] boolValue];
    panel.source=usedSel?[NSString stringWithFormat:@"%@ · 选中内容",[self currentHostName]]:
        [plan[@"resume"] boolValue]?@"接续上次选择":
        [plan[@"deep"] boolValue]?@"本机深度复核":
        [NSString stringWithFormat:@"%@ · 点选加入",[self currentHostName]];
    [self armDismiss];
    if(keys&&handler)RegisterEventHotKey(kVK_Tab,0,(EventHotKeyID){'SWis',1},GetApplicationEventTarget(),0,&tab);
    [panel present:found anchor:rect shortcuts:tab!=NULL];
    NSArray *ids=[found valueForKey:@"id"];
    if(![ids isEqual:lastIDs]){
        lastIDs=ids;center([@[@"event",@"suggest"] arrayByAddingObjectsFromArray:ids]);
    }
}
- (void)invoke {
    // 严格遵守仅在主对话输入框聚焦时响应快捷搜索
    if(paused||!trusted()||![self focused]||!editor||!activeHost)return;
    if(palette.visible){[palette finish];return;}
    [self hide:YES];
    originWindow=get(application,kAXFocusedWindowAttribute);
    originMark=windowMark(originWindow);
    originField=editor;
    originHostId=[self currentHostId];
    originWindowKey=windowKeyFor(originWindow,editor);
    id value=get(editor,kAXValueAttribute);
    original=[value isKindOfClass:NSString.class]&&[value length]<=65536?value:nil;

    // 优先读取主输入框内选中文字作为搜索初始查询
    NSString *query=original;
    CFRange selRange={0};
    if(ReadSelectionRange(editor,&selRange)&&selRange.length>=2&&selRange.length<=4096){
        NSString *sel=get(editor,kAXSelectedTextAttribute);
        if([sel isKindOfClass:NSString.class]&&sel.length>=2)query=sel;
    }

    NSArray *hostRows=core?takeFFIJSON(skiiil_get_host_catalog(core,originHostId.UTF8String)):@[];
    NSMutableArray *usableRows=[NSMutableArray new];
    if([hostRows isKindOfClass:NSArray.class]){
        for(NSDictionary *r in hostRows){
            if([r[@"kind"] isEqual:@"技能"]&&[@[@"已注册",@"手动调用"] containsObject:r[@"status"]])[usableRows addObject:r];
        }
    }
    NSDictionary *prefs=ReadJSON(store(@"preferences.json"));
    NSMutableArray *stars=[NSMutableArray array];
    for(id ids in prefs[@"stars"])if([ids isKindOfClass:NSArray.class])[stars addObjectsFromArray:ids];

    NSString *note=[NSString stringWithFormat:@"%@ · 收藏与最近使用",[self currentHostName]];
    palette.inDraft=@[];
    [palette openAt:bounds(group) rows:usableRows favorites:stars recent:[NSUserDefaults.standardUserDefaults arrayForKey:@"Recent"]?:@[] note:note];
    if(query.length>=2&&!Sensitive(query))[self analyze:query selection:nil trigger:@"manual_search"];
}
- (void)closeSearch {
    [self hide:YES];
    dispatch_async(dispatch_get_main_queue(),^{
        if(!self->palette.visible){self->original=nil;self->originField=nil;self->originWindow=nil;}
    });
}
- (void)searchFor:(NSString *)query {
    [queue cancelAllOperations];epoch++;[wait invalidate];
    if(query.length<2||Sensitive(query))return;
    wait=[NSTimer scheduledTimerWithTimeInterval:.15 repeats:NO block:^(NSTimer *t){
        if(self->palette.visible)[self analyze:query selection:nil trigger:@"manual_search"];
    }];
}
- (void)acceptSearch:(NSArray *)items hold:(BOOL)hold {
    if(!items.count||paused||writing||!trusted()||!owner||!owner.active)return;
    if(![originWindow isEqual:get(application,kAXFocusedWindowAttribute)]||originMark!=windowMark(originWindow))return;
    if(!original){[self offerCopy:items hold:hold];return;}
    NSString *snapshot=original;
    id field=originField,window=originWindow;
    NSUInteger mark=originMark;
    NSInteger token=epoch;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,65*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        if(self->epoch!=token||self->paused||!trusted()||
           ![window isEqual:get(self->application,kAXFocusedWindowAttribute)]||
           mark!=windowMark(window)||![snapshot isEqual:get(field,kAXValueAttribute)]){
            NSBeep();return;
        }
        if(![self->editor isEqual:field]||![self focused]){[self offerCopy:items hold:hold];return;}
        [self insertItems:items pending:items hold:hold before:snapshot];
    });
}
- (void)pick:(NSInteger)i {
    if(i==-1&&bubble.visible){[self hide:NO];return;}
    if(!trusted()||![self focused]){[self hide:YES];return;}
    if(i==-3){
        panel.expanded=!panel.expanded;
        [panel present:choices anchor:bounds(group) shortcuts:tab!=NULL];return;
    }
    if(i==-1){[self hide:NO];return;}
    if(!choices.count||i>=(NSInteger)choices.count||i<-2||(panel.discussion&&i>0))return;
    NSString *before=draft;
    if(![get(editor,kAXValueAttribute) isEqual:before]){[self hide:YES];return;}
    if(i>=0&&choices.count>1&&!panel.discussion&&(NSEvent.modifierFlags&NSEventModifierFlagShift)){
        if(!panelBatch)panelBatch=[NSMutableArray new];
        if([panelBatch containsObject:choices[i]])[panelBatch removeObject:choices[i]];
        else [panelBatch addObject:choices[i]];
        panel.batch=[panelBatch valueForKey:@"id"];
        [panel present:choices anchor:bounds(group) shortcuts:tab!=NULL];return;
    }
    NSArray *chosen=i==-2?(panelBatch.count?[panelBatch copy]:choices):@[choices[i]];
    NSArray *pending=i==-2?chosen:[choices subarrayWithRange:NSMakeRange(i,choices.count-i)];
    [self insertItems:chosen pending:pending hold:panel.discussion before:before];
}
- (void)remember:(NSArray *)items {
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    NSMutableArray *ids=[[defaults arrayForKey:@"Recent"] mutableCopy]?:[NSMutableArray array];
    for(NSDictionary *item in items.reverseObjectEnumerator){
        [ids removeObject:item[@"id"]];[ids insertObject:item[@"id"] atIndex:0];
    }
    [defaults setObject:[ids subarrayWithRange:NSMakeRange(0,MIN(8,ids.count))] forKey:@"Recent"];
}
- (void)offerCopyText:(NSString *)text fallbackItems:(NSArray *)items hold:(BOOL)hold {
    NSAlert *alert=[NSAlert new];alert.messageText=@"无法安全加入草稿";
    alert.informativeText=@"请重新聚焦原主输入框再试，或仅复制技能提示词。";
    [alert addButtonWithTitle:@"取消"];[alert addButtonWithTitle:@"复制提示词"];
    if([alert runModal]==NSAlertSecondButtonReturn){
        NSString *copyStr=text.length?text:Instruction(items,hold);
        NSPasteboard *board=NSPasteboard.generalPasteboard;
        [board clearContents];[board setString:copyStr forType:NSPasteboardTypeString];
    }
}
- (void)offerCopy:(NSArray *)items hold:(BOOL)hold {
    [self offerCopyText:nil fallbackItems:items hold:hold];
}
- (void)insertItems:(NSArray *)items pending:(NSArray *)pending hold:(BOOL)hold before:(NSString *)before {
    if(writing||![self focused]||!trusted()||!core||!activeHost)return;
    id field=editor,window=get(editor,kAXWindowAttribute);
    NSUInteger mark=windowMark(window);
    NSString *hostId=[self currentHostId];
    NSString *wkey=windowKeyFor(window,field);
    BOOL (^valid)(void)=^BOOL{
        return trusted()&&[self focused]&&[field isEqual:self->editor]&&windowMark(window)==mark;
    };
    BOOL (^winValid)(void)=^BOOL{
        return trusted()&&!self->paused&&self->owner&&self->owner.active&&!self->owner.terminated&&
            [window isEqual:get(self->application,kAXFocusedWindowAttribute)]&&windowMark(window)==mark;
    };
    if(!valid()||![before isEqual:get(field,kAXValueAttribute)])return;
    hold=hold||[before rangeOfString:@"先讨论|只讨论|先探讨|不改代码|先别做" options:NSRegularExpressionSearch].location!=NSNotFound;

    NSMutableArray *stepObjs=[NSMutableArray new];
    for(NSDictionary *it in items){
        [stepObjs addObject:@{
            @"id":it[@"id"]?:@"",
            @"title":it[@"title"]?:@"",
            @"ambiguous":@([it[@"ambiguous"] boolValue]),
            @"prompt_hint":it[@"prompt_hint"]?:it[@"desc"]?:@""
        }];
    }
    NSDictionary *req=@{
        @"host_id":hostId,
        @"window_key":wkey,
        @"draft":before,
        @"steps":stepObjs,
        @"hold":@(hold),
        @"toggle":@YES
    };
    id parsed=takeFFIJSON(skiiil_plan_insertion(core,encodeJSON(req).UTF8String));
    [self hide:YES];
    if(![parsed isKindOfClass:NSDictionary.class]){[self offerCopy:items hold:hold];return;}
    NSDictionary *edit=parsed;
    if([edit[@"unchanged"] boolValue]){[bubble show:@"已在草稿中" anchor:bounds(group)];[self armDismiss];return;}

    writing=YES;
    NSString *failReason=nil,*insertNote=nil;
    BOOL ok=ApplyInsertionChunks(field,owner.processIdentifier,edit,^BOOL{
        return valid();
    },^BOOL{
        return winValid();
    },&failReason,&insertNote);
    if(!ok){
        writing=NO;
        [self record:failReason?:@"目标或选区无法确认"];
        [self offerCopyText:edit[@"insert"] fallbackItems:items hold:hold];
        return;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,240*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        self->writing=NO;
        if(!winValid())return;
        NSString *echo=get(field,kAXValueAttribute),*expected=edit[@"echo"];
        BOOL nativeMode=[edit[@"native_trigger_mode"] boolValue];
        NSString *skillTok=edit[@"trigger_skill"]?:@"";
        BOOL exactMatch=[echo isEqual:expected]||[echo isEqual:[expected stringByAppendingString:@"\n"]]||
            ([expected hasSuffix:@"\n"]&&[expected isEqual:[echo stringByAppendingString:@"\n"]]);
        // 若客户端把 /skill 或 $skill 折叠成了原生指令标签，echo 可能包含 \uFFFC 或保留原文与技能短名
        BOOL chipMatch=nativeMode&&[echo isKindOfClass:NSString.class]&&[echo containsString:before]&&
            ([echo containsString:@"\uFFFC"]||(skillTok.length&&[echo.lowercaseString containsString:skillTok.lowercaseString])||[insertNote isEqual:@"原生标签已点击落定"]);
        if(!exactMatch&&!chipMatch){
            [self->bubble show:@"请核对草稿" anchor:bounds(self->group)];[self armDismiss];return;
        }
        self->observedLength=[get(field,kAXNumberOfCharactersAttribute) integerValue];
        NSMutableDictionary *committedPlan=[edit mutableCopy];
        committedPlan[@"echo"]=echo;
        NSDictionary *commitReq=@{
            @"host_id":hostId,
            @"window_key":wkey,
            @"plan":committedPlan,
            @"pending_steps":[pending valueForKey:@"id"]?:@[]
        };
        if(self->core)skiiil_commit_insertion(self->core,encodeJSON(commitReq).UTF8String);
        BOOL adding=[edit[@"added"] count]>0;
        [self record:adding?(insertNote.length?insertNote:@"草稿已核对"):@"已移除自动插入项"];
        if(self->library.window.visible)[self captureComposer];
        if(adding){
            [self remember:items];
            center([@[@"event",@"accept"] arrayByAddingObjectsFromArray:edit[@"added"]]);
        }
        BOOL chipped=[insertNote isEqual:@"原生标签已点击落定"]||[echo containsString:@"\uFFFC"];
        NSString *toast=adding?(nativeMode&&!chipped?@"✓ 已输入 · ↩ 确认标签":@"✓ 已加入"):@"✓ 已移除";
        [self->bubble show:toast anchor:bounds(self->group)];
        [self armDismiss];NSInteger token=self->epoch;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,1100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            if(token==self->epoch)[self hide:NO];
        });
    });
}
- (void)clearContext:(id)sender {
    if(core&&activeHost&&editor){
        id win=get(editor,kAXWindowAttribute);
        skiiil_session_clear(core,[self currentHostId].UTF8String,windowKeyFor(win,editor).UTF8String);
    }
    if(catalog.project){
        catalog.project=nil;localRows=nil;
        if(!catalog.paused)[catalog start];
    }
    if(sender){[self hide:YES];lastIDs=nil;}
}
- (void)selectProject:(id)sender {
    if(!editor||!core||!activeHost)return;
    NSOpenPanel *picker=NSOpenPanel.openPanel;
    picker.canChooseDirectories=YES;picker.canChooseFiles=NO;picker.allowsMultipleSelection=NO;
    picker.prompt=@"允许本次读取";
    picker.message=@"允许在当前输入框中检查项目清单、AGENTS.md、README.md、DECISIONS.md 并监听项目技能目录。每份最多 64 KB，项目技能仅在内存保留，不自动执行。";
    if([picker runModal]==NSModalResponseOK){
        id win=get(editor,kAXWindowAttribute);
        skiiil_bind_project(core,[self currentHostId].UTF8String,windowKeyFor(win,editor).UTF8String,picker.URL.path.UTF8String);
        catalog.project=picker.URL;localRows=ProjectSkills(picker.URL);
        if(!catalog.paused)[catalog start];
    }
}
- (void)activation:(NSNotification *)note {
    NSRunningApplication *front=NSWorkspace.sharedWorkspace.frontmostApplication;
    if(![self isTargetActive:front]){
        if(front.processIdentifier!=NSProcessInfo.processInfo.processIdentifier)libraryTarget=nil;
        [self detach];owner=nil;application=nil;activeHost=nil;
    }else [self tick];
}
- (void)toggle:(id)sender {
    libraryTarget=nil;paused=!paused;[NSUserDefaults.standardUserDefaults setBool:paused forKey:@"Paused"];[self detach];[self tick];
}
- (void)keyboard:(id)sender {
    keys=!keys;[NSUserDefaults.standardUserDefaults setBool:keys forKey:@"Hotkeys"];[self hide:NO];
}
- (void)authorize:(id)sender {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];
}
- (void)record:(NSString *)reason {
    lastReason=reason;
    if(!diagnosticLog)diagnosticLog=[NSMutableArray new];
    [diagnosticLog insertObject:@[[NSDateFormatter localizedStringFromDate:NSDate.date dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle],reason] atIndex:0];
    if(diagnosticLog.count>8)[diagnosticLog removeLastObject];
}
- (void)loadLibrary {
    if(!library||!core)return;
    NSInteger revision=++snapshotGeneration;
    [backend addOperationWithBlock:^{
        NSDictionary *data=commandResult(@[@"native"])?:@{};
        id allRows=takeFFIJSON(skiiil_get_host_catalog(self->core,"all"));
        dispatch_async(dispatch_get_main_queue(),^{
            if(revision!=self->snapshotGeneration)return;
            [self supply:data coreRows:[allRows isKindOfClass:NSArray.class]?allRows:@[]];
        });
    }];
}
- (NSString *)hostCountSummary {
    if(!hostCounts.count)return [NSString stringWithFormat:@"%ld 项可推荐",(long)knownCount];
    NSMutableArray *parts=[NSMutableArray new];
    for(NSString *k in [[hostCounts allKeys] sortedArrayUsingSelector:@selector(compare:)]){
        NSInteger n=[hostCounts[k] integerValue];
        if(n>0)[parts addObject:[NSString stringWithFormat:@"%@ %ld",k,(long)n]];
    }
    return parts.count?[parts componentsJoinedByString:@" · "]:@"等待目录同步";
}
- (void)supply:(NSDictionary *)data coreRows:(NSArray *)coreRows {
    NSMutableDictionary *settings=[data[@"settings"] mutableCopy]?:[NSMutableDictionary new];
    settings[@"auto"]=paused?@"off":@"on";settings[@"tab"]=keys?@"on":@"off";
    settings[@"watch"]=catalog.paused?@"off":@"on";
    settings[@"login"]=SMAppService.mainAppService.status==SMAppServiceStatusEnabled?@"on":@"off";
    NSMutableDictionary *info=[data mutableCopy]?:[NSMutableDictionary new];info[@"settings"]=settings;
    library.data=info;library.watch=catalog.state;
    library.connection=trusted()?@"已授权":@"等待授权";
    library.recent=[NSUserDefaults.standardUserDefaults arrayForKey:@"Recent"]?:@[];
    NSMutableArray *rows=[NSMutableArray new],*saved=[NSMutableArray new];
    for(NSArray *ids in data[@"prefs"][@"stars"])if(ids.count==1)[saved addObject:ids[0]];
    for(NSDictionary *entry in coreRows){
        if(![entry[@"kind"] isEqual:@"技能"]||[@[@"已移除",@"已停用"] containsObject:entry[@"status"]])continue;
        NSMutableDictionary *r=entry.mutableCopy;
        r[@"usable"]=@([@[@"已注册",@"手动调用"] containsObject:entry[@"status"]]);
        r[@"new"]=@([entry[@"is_new"] boolValue]);
        [rows addObject:r];
    }
    for(NSDictionary *item in localRows.allValues){
        NSMutableDictionary *r=item.mutableCopy;r[@"usable"]=@NO;[rows addObject:r];
    }
    NSArray *top=@[@"grill-me",@"brainstorming",@"imagegen",@"impeccable",@"ui-ux-pro-max",@"code-review",@"prototype",@"spreadsheets"];
    [rows sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){
        NSUInteger i=[top indexOfObject:ShortName(a[@"id"]).lowercaseString],j=[top indexOfObject:ShortName(b[@"id"]).lowercaseString];
        return i==j?[a[@"title"] localizedStandardCompare:b[@"title"]]:[@(i) compare:@(j)];
    }];
    NSMutableArray *details=[@[
        @[@"辅助功能",library.connection],
        @[@"自动推荐",paused?@"已暂停":@"已开启 · 多宿主并发混合监听"],
        @[@"监听范围",@"仅白名单智能体主对话输入框（含框内划词）"],
        @[@"主输入框识别",composerDiag?:@"等待聚焦白名单智能体主输入框"],
        @[@"技能目录",catalog.state?:@"等待初始化"],
        @[@"各宿主可推荐",[self hostCountSummary]],
        @[@"本机模型路由",modelStatus?:@"尚未检测"],
        @[@"快捷键",[settings[@"shortcut"] isEqual:@"off"]?@"已关闭":lastConflict?@"检测到冲突":@"仅主输入框聚焦时生效"],
        @[@"最近一次判断",lastReason?:@"暂无记录"],
        @[@"触发方式",lastTrigger?:@"—"],
        @[@"耗时",lastLatency?:@"—"],
        @[@"近期事件"]
    ] mutableCopy];
    if(diagnosticLog.count)[details addObjectsFromArray:diagnosticLog];
    library.diagnostics=details;
    [library loadRows:rows favorites:saved];
}
- (void)nativeCommand:(NSString *)key value:(NSString *)value {
    BOOL on=[value isEqual:@"on"];
    if([key isEqual:@"refresh"]){[self refresh:nil];return;}
    if([key isEqual:@"settings"]){[library displayPage:@"设置"];return;}
    if([key isEqual:@"changes"]){[library displayPage:@"更新说明"];return;}
    if([key isEqual:@"permission"]){[self authorize:nil];return;}
    if([key isEqual:@"github"]){[NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"https://github.com/ZXI1986/SkillWisp"]];return;}
    if([key isEqual:@"clear"]){[self clearContext:nil];libraryTarget=nil;}
    else if([key isEqual:@"logs"]){lastReason=nil;lastLatency=nil;lastTrigger=nil;[diagnosticLog removeAllObjects];}
    else if([key isEqual:@"recent"])[NSUserDefaults.standardUserDefaults removeObjectForKey:@"Recent"];
    else if([key isEqual:@"project"]){[self returnToComposer:nil];return;}
    else if([key isEqual:@"watch"]){if(on==catalog.paused)[self pauseWatch:nil];}
    else if([key isEqual:@"auto"]){if(on==paused)[self toggle:nil];}
    else if([key isEqual:@"tab"]){if(on!=keys)[self keyboard:nil];}
    else if([key isEqual:@"login"]){
        NSError *error=nil;
        if(on)[SMAppService.mainAppService registerAndReturnError:&error];else [SMAppService.mainAppService unregisterAndReturnError:&error];
        if(error)[NSApp presentError:error];
    }else{
        if(([key isEqual:@"mode"]&&[value isEqual:@"deep"])||([key isEqual:@"local7B"]&&[value isEqual:@"allow"])){
            NSAlert *a=[NSAlert new];a.messageText=@"允许本机对话模型复核？";a.informativeText=@"疑难任务的部分脱敏文字和候选技能名会交给本机回环模型服务。";
            [a addButtonWithTitle:@"允许本机复核"];[a addButtonWithTitle:@"取消"];
            if([a runModal]!=NSAlertFirstButtonReturn){[self loadLibrary];return;}
        }
        BOOL rule=[@[@"prefer",@"mute",@"reset",@"save",@"unstar"] containsObject:key];
        NSArray *args=rule?@[key,value]:@[@"setting",key,value];
        [backend addOperationWithBlock:^{
            NSDictionary *result=commandResult(args);
            if(self->core)skiiil_reload_config(self->core);
            dispatch_async(dispatch_get_main_queue(),^{
                if(!result){[self record:@"设置未保存"];NSBeep();}
                self->configuration=ReadJSON(store(@"recommendation.json"));
                [self applyAppearance];
                if([key isEqual:@"mode"])[self probeModelsAsync];
                [self loadLibrary];
            });
        }];
        return;
    }
    [self loadLibrary];
}
- (void)applyAppearance {
    NSString *theme=configuration[@"theme"];
    NSApp.appearance=[theme isEqual:@"dark"]?[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]:
        [theme isEqual:@"light"]?[NSAppearance appearanceNamed:NSAppearanceNameAqua]:nil;
    [NSUserDefaults.standardUserDefaults setBool:[configuration[@"reduce"] isEqual:@"on"] forKey:@"ReduceMotion"];
}
- (void)captureComposer {
    if(![self focused]||!trusted()||!activeHost)return;
    id window=get(editor,kAXWindowAttribute),value=get(editor,kAXValueAttribute);
    if(!window||![value isKindOfClass:NSString.class]||[value length]>65536)return;
    libraryTarget=@{@"owner":owner,@"host":activeHost,@"field":editor,@"window":window,
                    @"mark":@(windowMark(window)),@"draft":value,
                    @"time":@(NSProcessInfo.processInfo.systemUptime)};
}
- (void)waitAndInsertBack:(NSDictionary *)dest items:(NSArray *)items hold:(BOOL)hold attempt:(NSInteger)attempt {
    [self tick];
    id field=dest[@"field"];
    NSRunningApplication *app=dest[@"owner"];
    BOOL ready=app.active&&[self focused]&&[self->editor isEqual:field]&&
        [dest[@"mark"] unsignedIntegerValue]==windowMark(dest[@"window"])&&
        [get(field,kAXValueAttribute) isEqual:dest[@"draft"]];
    if(ready){
        if(items)[self insertItems:items pending:items hold:hold before:dest[@"draft"]];
        else [self selectProject:nil];
        return;
    }
    // 柔性退避轮询：最多等待 600 ms（15 次 × 40 ms），解决跨桌面/窗口唤醒超时误判
    if(attempt<15&&!app.terminated){
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,40*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            [self waitAndInsertBack:dest items:items hold:hold attempt:attempt+1];
        });
        return;
    }
    [self record:@"目标变化或切窗超时，停止插入"];
    if(items)[self offerCopy:items hold:hold];
}
- (void)returnToComposer:(NSArray *)items {
    NSDictionary *dest=libraryTarget;
    NSRunningApplication *app=dest[@"owner"];
    BOOL hold=[dest[@"draft"] rangeOfString:@"先讨论|只讨论|先探讨|不改代码|先别做" options:NSRegularExpressionSearch].location!=NSNotFound;
    if(!dest||!trusted()||paused||app.terminated||NSProcessInfo.processInfo.systemUptime-[dest[@"time"] doubleValue]>300){
        if(items)[self offerCopy:items hold:hold];else NSBeep();
        return;
    }
    BOOL close=![configuration[@"keepOpen"] isEqual:@"on"];
    if(close)[library.window orderOut:nil];
    if(@available(macOS 14,*))[app activateWithOptions:0];else [app activateWithOptions:NSApplicationActivateAllWindows];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,80*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        [self waitAndInsertBack:dest items:items hold:hold attempt:0];
    });
}
- (void)showLibrary:(NSString *)page {
    if(!library){
        library=[SkillLibrary new];__weak App *weak=self;
        library.command=^(NSString *key,NSString *value){[weak nativeCommand:key value:value];};
        library.favorite=^(NSString *key,BOOL save){[weak nativeCommand:save?@"save":@"unstar" value:key];};
        library.reloadCatalog=^{[weak refresh:nil];};
        library.useSkills=^(NSArray *rows){[weak returnToComposer:rows];};
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(libraryClosed:) name:NSWindowWillCloseNotification object:library.window];
    }
    if(owner&&owner.active){libraryTarget=nil;[self captureComposer];}
    if(activeHost[@"id"])library.activeHostFilter=activeHost[@"id"];
    [self hide:YES];[self loadLibrary];
    [library displayPage:page];[library.window makeKeyAndOrderFront:nil];
    if(@available(macOS 14,*))[NSApp activate];else [NSApp activateIgnoringOtherApps:YES];
}
- (void)libraryClosed:(NSNotification *)note{libraryTarget=nil;}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)flag{[self showLibrary:@"技能库"];return YES;}
- (void)openCenter:(id)sender{[self showLibrary:@"技能库"];}
- (void)settings:(id)sender{[self showLibrary:@"设置"];}
- (void)quick:(id)sender{if([self focused])[self invoke];else{[self openCenter:nil];[library focusSearch];}}
- (void)about:(id)sender{[NSApp orderFrontStandardAboutPanel:nil];}
- (void)refresh:(id)sender{[catalog refresh];}
- (void)pauseWatch:(id)sender {
    BOOL resume=catalog.paused;
    [NSUserDefaults.standardUserDefaults setBool:!resume forKey:@"WatchPaused"];
    if(resume)[catalog start];else [catalog stop];
}
- (void)probeModelsAsync {
    if(!core)return;
    [backend addOperationWithBlock:^{
        id report=takeFFIJSON(skiiil_probe_models(self->core));
        NSString *summary=[report isKindOfClass:NSDictionary.class]?(report[@"summary"]?:@"内置规则 + BM25"):@"内置规则 + BM25";
        BOOL hasLocal=[report isKindOfClass:NSDictionary.class]&&[report[@"active_tier"] isEqual:@"l2_local_service"];
        dispatch_async(dispatch_get_main_queue(),^{
            self->modelStatus=hasLocal?[summary stringByAppendingString:@" · 正在预热向量索引"]:summary;
            [self loadLibrary];
        });
        if(hasLocal&&self->core){
            id warmed=takeFFIJSON(skiiil_warm_vectors(self->core));
            NSUInteger okCount=0;
            if([warmed isKindOfClass:NSDictionary.class]){
                for(NSNumber *v in [(NSDictionary *)warmed allValues])if([v boolValue])okCount++;
            }
            dispatch_async(dispatch_get_main_queue(),^{
                self->modelStatus=okCount?[summary stringByAppendingString:@" · 向量索引就绪"]:summary;
                [self loadLibrary];
            });
        }
    }];
}
- (void)setupCatalog {
    catalog=[Catalog new];
    catalog.roots=[@[
        @"~/.codex/skills",
        @"~/.agents/skills",
        @"~/.codex/plugins/cache",
        @"~/.codex/config.toml",
        @"~/.gemini/config/skills",
        @"~/.gemini/config/plugins",
        @"~/.claude/skills",
        @"~/.claude/commands",
        @"~/.workbuddy/skills",
        @"~/.codebuddy/skills"
    ] valueForKey:@"stringByExpandingTildeInPath"];
    __weak App *weak=self;
    catalog.onCustomSync=^(void (^done)(BOOL)){
        App *strong=weak;
        if(!strong||!strong->core){done(NO);return;}
        [strong->backend addOperationWithBlock:^{
            id counts=takeFFIJSON(skiiil_sync_all_hosts(strong->core));
            BOOL ok=[counts isKindOfClass:NSDictionary.class];
            NSUInteger total=0;
            if(ok){
                for(NSNumber *v in [(NSDictionary *)counts allValues])total+=v.unsignedIntegerValue;
            }
            dispatch_async(dispatch_get_main_queue(),^{
                if(ok){
                    strong->hostCounts=counts;
                    strong->knownCount=total;
                }
                done(ok);
            });
        }];
    };
    catalog.onStatus=^(NSString *state){[weak loadLibrary];};
    catalog.onUpdate=^(BOOL ok){
        App *strong=weak;if(!strong)return;
        if(strong->catalog.project)strong->localRows=ProjectSkills(strong->catalog.project);
        if(!ok)[strong record:@"目录同步异常，保留上次快照"];
        [strong probeModelsAsync];
        [strong loadLibrary];
    };
    if([NSUserDefaults.standardUserDefaults boolForKey:@"WatchPaused"])[catalog stop];
    else [catalog start];
}
- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];
    NSString *label=!trusted()?@"等待辅助功能授权":paused?@"已暂停":
        (editor&&activeHost)?[NSString stringWithFormat:@"已连接 %@ 主输入框",[self currentHostName]]:
        @"混合监听中 · 等待白名单主输入框";
    [menu addItemWithTitle:[@"skiiil 0.5  ·  " stringByAppendingString:label] action:nil keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    if(!trusted())[menu addItemWithTitle:@"打开辅助功能设置…" action:@selector(authorize:) keyEquivalent:@""];
    [menu addItemWithTitle:[NSString stringWithFormat:@"技能%@ · %@",catalog.state?:@"初始化",[self hostCountSummary]] action:nil keyEquivalent:@""];
    if(lastConflict)[menu addItemWithTitle:@"快捷键冲突 · 请在设置中更换" action:nil keyEquivalent:@""];
    [menu addItemWithTitle:@"技能库" action:@selector(openCenter:) keyEquivalent:@"o"];
    NSString *hint=@{@"option":@"⌥ Space",@"control":@"⌃ ⌥ Space",@"shift":@"⇧ ⌥ Space",@"off":@""}[configuration[@"shortcut"]?:@"option"];
    [menu addItemWithTitle:[@"快速搜索    " stringByAppendingString:hint?:@""] action:@selector(quick:) keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:paused?@"恢复推荐":@"暂停推荐" action:@selector(toggle:) keyEquivalent:@"p"];
    [menu addItemWithTitle:@"刷新全部宿主技能目录" action:@selector(refresh:) keyEquivalent:@"r"];
    [menu addItemWithTitle:@"运行诊断…" action:@selector(openDiagnostics:) keyEquivalent:@""];
    [menu addItemWithTitle:@"设置…" action:@selector(settings:) keyEquivalent:@","];
    [menu addItemWithTitle:@"关于 skiiil" action:@selector(about:) keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"退出 skiiil" action:@selector(terminate:) keyEquivalent:@"q"];
    for(NSMenuItem *m in menu.itemArray)if(m.action&&m.action!=@selector(terminate:))m.target=self;
}
- (void)openDiagnostics:(id)sender{[self showLibrary:@"运行诊断"];}
- (void)applicationDidFinishLaunching:(NSNotification *)n {
    paused=[NSUserDefaults.standardUserDefaults boolForKey:@"Paused"];
    keys=[NSUserDefaults.standardUserDefaults boolForKey:@"Hotkeys"];
    status=[NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    needsPermission=trusted();
    NSMenu *menu=[NSMenu new];menu.delegate=self;status.menu=menu;
    panel=[SuggestionPanel new];__weak App *weak=self;panel.choose=^(NSInteger i){[weak pick:i];};
    palette=[Palette new];bubble=[Capsule new];
    palette.search=^(NSString *q){[weak searchFor:q];};
    palette.closed=^{[weak closeSearch];};
    palette.accept=^(NSArray *items,BOOL hold){[weak acceptSearch:items hold:hold];};
    queue=[NSOperationQueue new];queue.maxConcurrentOperationCount=1;
    backend=[NSOperationQueue new];backend.maxConcurrentOperationCount=1;

    NSString *homePath=NSHomeDirectory();
    NSString *statePath=[@"~/.codex/command-assistant" stringByExpandingTildeInPath];
    NSString *assetsPath=resource(@"Center/assets");
    core=skiiil_engine_new(homePath.UTF8String,statePath.UTF8String,assetsPath.UTF8String);

    configuration=ReadJSON(store(@"recommendation.json"));[self applyAppearance];
    EventTypeSpec type={kEventClassKeyboard,kEventHotKeyPressed};
    InstallApplicationEventHandler(hot,1,&type,(__bridge void*)self,&handler);
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(activation:) name:NSWorkspaceDidActivateApplicationNotification object:nil];
    [NSTimer scheduledTimerWithTimeInterval:.16 repeats:YES block:^(NSTimer *t){[self tick];}];
    [self setupCatalog];
    if([NSProcessInfo.processInfo.arguments containsObject:@"--library"])[self openCenter:nil];
    if(!trusted()){
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge NSString*)kAXTrustedCheckOptionPrompt:@YES});
    }
    [self tick];
}
- (void)applicationWillTerminate:(NSNotification *)note {
    [catalog stop];[self detach];
    if(core){skiiil_engine_free(core);core=NULL;}
}
@end
int main(int argc,const char **argv){
    @autoreleasepool{
        [NSApplication sharedApplication];[NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        static App *app;app=[App new];NSApp.delegate=app;[NSApp run];
        return 0;
    }
}
