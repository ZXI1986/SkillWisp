#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#import <ApplicationServices/ApplicationServices.h>
#import "Panel.h"
#import "Palette.h"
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
    NSTimeInterval until=NSProcessInfo.processInfo.systemUptime+(request[@"warm"]?65:request[@"deep"]?5:1.4);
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
- (void)selectionChanged;
- (void)invoke;

@end
static void changed(AXObserverRef o,AX item,CFStringRef name,void *data){
    App *app=(__bridge App *)data;
    if(CFEqual(name,kAXSelectedTextChangedNotification))[app selectionChanged];
    else [app changed:item];
}
static OSStatus hot(EventHandlerCallRef ref,EventRef event,void *ptr){
    EventHotKeyID key;
    if(GetEventParameter(event,kEventParamDirectObject,typeEventHotKeyID,NULL,sizeof(key),NULL,&key)!=noErr||key.signature!='SWis')return eventNotHandledErr;
    if(key.id==3)[(__bridge App *)ptr invoke];else [(__bridge App *)ptr pick:key.id==1?0:-1];return noErr;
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
    BOOL paused,keys,needsPermission;
    EventHotKeyRef tab,esc;
    EventHandlerRef handler;
    NSInteger epoch,observedLength;
    Palette *palette;
    Capsule *bubble;
    EventHotKeyRef shortcut;
    NSString *keyName;
    NSDictionary *configuration;
    NSTimer *selectionTimer;
    NSTimeInterval activity,nextCheck;
    BOOL selected,conflict,asking;
    NSUInteger selectionMark;
    id originWindow,originField;
    NSUInteger originMark;
    NSString *original;
    id mouseMonitor;

}
- (void)unhook {
    if(tab){UnregisterEventHotKey(tab);tab=NULL;}
    if(esc){UnregisterEventHotKey(esc);esc=NULL;}
}
- (void)hide:(BOOL)immediate {
    [queue cancelAllOperations];[self unhook];[wait invalidate];wait=nil;draft=nil;choices=nil;epoch++;
    [panel dismiss:immediate];[bubble dismiss];selected=NO;asking=NO;
    if(palette.visible)[palette finish];
    [selectionTimer invalidate];selectionTimer=nil;

}
- (void)detach {
    if(shortcut){UnregisterEventHotKey(shortcut);shortcut=NULL;}
    keyName=nil;conflict=NO;

    if(observer){
        if(editor)AXObserverRemoveNotification(observer,ax(editor),kAXValueChangedNotification);
        CFRunLoopRemoveSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),kCFRunLoopCommonModes);
        CFRelease(observer);observer=NULL;
    }
    [self hide:YES];editor=nil;group=nil;lastIDs=nil;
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
        if(denied)[self clearContext:nil];
        if(editor||application){[self detach];owner=nil;application=nil;}return;
    }
    if(!owner || owner.processIdentifier!=front.processIdentifier || owner.terminated){
        [self detach];owner=front;
        application=CFBridgingRelease(AXUIElementCreateApplication(front.processIdentifier));
        AXUIElementSetMessagingTimeout(ax(application),.15);
    }
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if(now>=nextCheck){
        nextCheck=now+.5;
        NSDictionary *cfg=ReadJSON(store(@"recommendation.json"));
        if(configuration&&![configuration isEqual:cfg])[self hide:YES];
        configuration=cfg;
    }
    [self bindShortcut];
    if(palette.visible){
        if(![originWindow isEqual:get(application,kAXFocusedWindowAttribute)]||originMark!=windowMark(originWindow))[palette finish];
        return;
    }
    if(Hovering(panel)||Hovering(bubble))activity=now;
    if((choices||bubble.visible)&&now-activity>10)[self hide:NO];
    id f=get(application,kAXFocusedUIElementAttribute);
    if(editor&&[editor isEqual:f]){
        // AXValueChanged can arrive before the new count is readable, or be coalesced.
        // Track size only while focused. Read the actual value only after the pause.
        NSNumber *count=get(editor,kAXNumberOfCharactersAttribute);
        if(count&&count.integerValue!=observedLength){
            observedLength=count.integerValue;
            if(!wait.valid&&!selected)[self changed:ax(editor)];
        }
        if(scope&&scopeMark!=windowMark(get(editor,kAXWindowAttribute))){
            BOOL pending=wait.valid;
            [self hide:YES];[self clearContext:nil];lastIDs=nil;
            if(pending)[self changed:ax(editor)];
        }
        if(choices){
            NSRect r=bounds(group);
            if(NSIsEmptyRect(r)||![self focused])[self hide:YES];else [panel follow:r];
        }
        return;
    }
    if(editor){[self detach];[self bindShortcut];}
    if(!observer&&AXObserverCreate(front.processIdentifier,changed,&observer)==kAXErrorSuccess){
        AXObserverAddNotification(observer,ax(application),kAXSelectedTextChangedNotification,(__bridge void*)self);
        CFRunLoopAddSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),kCFRunLoopCommonModes);
    }
    if(![self isComposer:f])return;
    editor=f;group=get(f,kAXParentAttribute);
    observedLength=[get(editor,kAXNumberOfCharactersAttribute) integerValue];
    if(observer){
        AXObserverAddNotification(observer,ax(f),kAXValueChangedNotification,(__bridge void*)self);
        AXObserverAddNotification(observer,ax(f),kAXSelectedTextChangedNotification,(__bridge void*)self);
    }
}
- (void)changed:(AX)element {
    if(![(__bridge id)element isEqual:editor]||paused)return;
    [self hide:NO];
    if(!target(owner))return;
    // Avoid discarding the first edit when the event precedes the AX value update.
    NSNumber *count=get(editor,kAXNumberOfCharactersAttribute);
    if(count)observedLength=count.integerValue;
    wait=[NSTimer scheduledTimerWithTimeInterval:.6 repeats:NO block:^(NSTimer *t){[self suggest];}];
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
    if(![self focused]||![self isComposer:editor]||[self selection:NO])return;
    NSNumber *count=get(editor,kAXNumberOfCharactersAttribute);
    if(!count)return;
    observedLength=count.integerValue;
    if(observedLength<=1){lastIDs=nil;insertedLength=0;return;}
    if(observedLength>65537)return;
    NSString *value=get(editor,kAXValueAttribute);
    if(![value isKindOfClass:NSString.class]||value.length>65536)return;
    [self bindContext];
    NSString *query=value;
    if(insertedLength&&value.length>=insertedLength&&
       [value substringToIndex:insertedLength].hash==insertedHash){
        query=[value substringFromIndex:insertedLength];
        if(query.length<2)return;
    }
    [self analyze:query value:value manual:NO];
}
- (void)bindShortcut {
    NSString *name=configuration[@"shortcut"]?:@"option";
    if([keyName isEqual:name])return;
    if(shortcut){UnregisterEventHotKey(shortcut);shortcut=NULL;}
    keyName=name;conflict=NO;
    if([name isEqual:@"off"])return;
    UInt32 modifiers=optionKey|([name isEqual:@"shift"]?shiftKey:[name isEqual:@"control"]?controlKey:0);
    conflict=!handler||RegisterEventHotKey(kVK_Space,modifiers,(EventHotKeyID){'SWis',3},GetApplicationEventTarget(),0,&shortcut)!=noErr;
}
- (void)armDismiss {
    activity=NSProcessInfo.processInfo.systemUptime;
    if(handler&&!esc)RegisterEventHotKey(kVK_Escape,0,(EventHotKeyID){'SWis',2},GetApplicationEventTarget(),0,&esc);
}
// A nonempty result with no text means a selection that cannot safely be read.
- (NSDictionary *)selection:(BOOL)includePointer {
    if(!application||!target(owner)||paused||!trusted())return nil;
    id win=get(application,kAXFocusedWindowAttribute);
    id focus=get(application,kAXFocusedUIElementAttribute);
    if([get(focus,kAXSubroleAttribute) isEqual:@"AXSecureTextField"])return @{@"unreadable":@YES};
    NSMutableArray *starts=[NSMutableArray array];
    if(focus)[starts addObject:focus];
    if(includePointer){
        NSPoint at=NSEvent.mouseLocation;AX hit=NULL;
        if(AXUIElementCopyElementAtPosition(ax(application),at.x,NSMaxY(NSScreen.screens.firstObject.frame)-at.y,&hit)==kAXErrorSuccess&&hit)
            [starts addObject:CFBridgingRelease(hit)];
    }
    BOOL unreadable=NO;
    for(id start in starts){
        if(![get(start,kAXWindowAttribute) isEqual:win])continue;
        id item=start;
        for(int d=0;item&&d<16;d++,item=get(item,kAXParentAttribute)){
            NSString *role=get(item,kAXRoleAttribute);
            BOOL web=[role isEqual:@"AXWebArea"];
            if([get(item,kAXSubroleAttribute) isEqual:@"AXSecureTextField"])break;
            if(!(web||[role isEqual:@"AXStaticText"]||[role isEqual:@"AXTextArea"]||[role isEqual:@"AXGroup"]))continue;
            id range=get(item,kAXSelectedTextRangeAttribute);
            CFRange r={0};
            BOOL valid=range&&CFGetTypeID((__bridge CFTypeRef)range)==AXValueGetTypeID()&&AXValueGetValue((__bridge AXValueRef)range,kAXValueCFRangeType,&r);
            if(valid&&r.length>65536)return @{@"unreadable":@YES};
            NSString *text=get(item,kAXSelectedTextAttribute);
            if([text isKindOfClass:NSString.class]&&text.length&&(!valid||r.length>0)){
                if(text.length>65536)return @{@"unreadable":@YES};
                NSRect box=NSZeroRect;CFTypeRef result=NULL;
                if(valid&&AXUIElementCopyParameterizedAttributeValue(ax(item),kAXBoundsForRangeParameterizedAttribute,(__bridge CFTypeRef)range,&result)==kAXErrorSuccess&&result){
                    if(CFGetTypeID(result)==AXValueGetTypeID())AXValueGetValue(result,kAXValueCGRectType,&box);
                    CFRelease(result);
                }
                if(NSIsEmptyRect(box)&&[item isEqual:editor])box=bounds(group);
                return @{@"text":text,@"rect":[NSValue valueWithRect:box],@"window":win,@"range":@(r.location)};
            }
            if((valid&&r.length)||(!valid&&!text&&[item isEqual:editor]))unreadable=YES;
            if(web||(!includePointer&&[item isEqual:editor]))break;
        }
    }
    return unreadable?@{@"unreadable":@YES}:nil;
}
- (void)selectionChanged {
    if(paused||palette.visible||!target(owner))return;
    [selectionTimer invalidate];
    if(selected)[self hide:YES];
    selectionTimer=[NSTimer scheduledTimerWithTimeInterval:.10 repeats:NO block:^(NSTimer *t){
        if(self->palette.visible||!target(self->owner)||NSEvent.pressedMouseButtons)return;
        NSDictionary *hit=[self selection:YES];
        if(!hit[@"text"])return;
        [self hide:YES];self->selected=YES;
        self->selectionMark=[hit[@"text"] hash]^[hit[@"range"] hash]^windowMark(hit[@"window"]);
        [self->bubble show:@"推荐技能" anchor:[hit[@"rect"] rectValue]];
        [self armDismiss];
    }];
}
- (void)mouse:(NSEvent *)event{
    if(!target(owner)||paused||Hovering(palette)||Hovering(panel)||Hovering(bubble))return;
    if(event.type==NSEventTypeLeftMouseUp)[self selectionChanged];
    else [self hide:NO];
}
- (void)bubbleClick {
    if(asking){
        [self hide:YES];
        NSAlert *alert=[NSAlert new];alert.messageText=@"允许本机 7B 复核？";
        alert.informativeText=@"智能模式遇到不明确的需求时，可将部分文字和候选技能名交给本机 Ollama。可在命令中心更改。";
        [alert addButtonWithTitle:@"允许本机复核"];[alert addButtonWithTitle:@"保持关闭"];
        center(@[@"setting",@"local7B",[alert runModal]==NSAlertFirstButtonReturn?@"allow":@"deny"]);return;
    }
    [self invoke];
}
- (void)invoke {
    if(paused||!target(owner)||!trusted())return;
    if(palette.visible){[palette finish];return;}
    BOOL fromSelection=selected;
    [self hide:YES];
    NSDictionary *hit=[self selection:YES];
    if(fromSelection&&selectionMark!=([hit[@"text"] hash]^[hit[@"range"] hash]^windowMark(hit[@"window"])))hit=nil;
    original=nil;originField=nil;
    originWindow=get(application,kAXFocusedWindowAttribute);originMark=windowMark(originWindow);
    NSString *query=hit[@"text"];
    NSString *note=@"收藏与最近使用";
    NSRect rect=hit?[hit[@"rect"] rectValue]:bounds(group);
    if(hit||fromSelection){
        note=query?@"已选文字 · 采纳仅复制提示词":@"无法读取选区，请重选或直接搜索";
    }else if([self focused]&&[self isComposer:editor]){
        [self bindContext];
        id value=get(editor,kAXValueAttribute);
        if([value isKindOfClass:NSString.class]&&[value length]<=65536){
            original=value;originField=editor;query=value;
        }else note=@"草稿不可读或过长，请直接搜索";
    }else note=@"未读到选区 · 搜索后可复制提示词";
    NSDictionary *prefs=ReadJSON(store(@"preferences.json"));
    NSArray *rows=AllowedSkills(ReadJSON(store(@"inventory.json"))[@"rows"],prefs);
    NSMutableArray *stars=[NSMutableArray array];
    for(id ids in prefs[@"stars"])if([ids isKindOfClass:NSArray.class])[stars addObjectsFromArray:ids];
    [palette openAt:rect rows:rows favorites:stars recent:[NSUserDefaults.standardUserDefaults arrayForKey:@"Recent"]?:@[] note:note];
    if(query.length>=2&&!Sensitive(query))[self analyze:query value:nil manual:YES];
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
        if(self->palette.visible)[self analyze:query value:nil manual:YES];
    }];
}
- (void)remember:(NSArray *)items {
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    NSMutableArray *ids=[[defaults arrayForKey:@"Recent"] mutableCopy]?:[NSMutableArray array];
    for(NSDictionary *item in items.reverseObjectEnumerator){
        [ids removeObject:item[@"id"]];[ids insertObject:item[@"id"] atIndex:0];
    }
    [defaults setObject:[ids subarrayWithRange:NSMakeRange(0,MIN(8,ids.count))] forKey:@"Recent"];
}
- (void)acceptSearch:(NSArray *)items hold:(BOOL)hold {
    if(!items.count||paused||!target(owner)||!trusted())return;
    if(![originWindow isEqual:get(application,kAXFocusedWindowAttribute)]||originMark!=windowMark(originWindow))return;
    if(!original){
        NSPasteboard *board=NSPasteboard.generalPasteboard;
        [board clearContents];[board setString:Instruction(items,hold) forType:NSPasteboardTypeString];
        [self remember:items];[bubble show:@"已复制提示词" anchor:NSZeroRect];[self armDismiss];return;
    }
    NSString *snapshot=original;
    id field=originField,window=originWindow;
    NSUInteger mark=originMark;
    NSInteger token=epoch;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,90*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        if(self->epoch!=token||![self focused]||![field isEqual:self->editor]||
           ![window isEqual:get(self->editor,kAXWindowAttribute)]||
           mark!=windowMark(window)||![snapshot isEqual:get(self->editor,kAXValueAttribute)]||[self selection:NO]){
            NSBeep();return;
        }
        self->choices=items;self->draft=snapshot;self->panel.discussion=hold;
        [self pick:-2];
    });
}
- (void)analyze:(NSString *)query value:(NSString *)value manual:(BOOL)manual {
    NSInteger token=epoch;
    NSDictionary *rules=aliases,*cfg=ReadJSON(store(@"recommendation.json"));
    NSString *setting=mode(),*sensitivity=cfg[@"sensitivity"]?:@"balanced";
    BOOL contextual=!manual||original!=nil;
    NSDictionary *state=@{@"mode":setting,@"project":contextual&&project?project:@{},@"prior":contextual&&memory?memory:@[],
        @"hold":@(contextual&&priorHold),@"manual":@(manual),@"sensitivity":sensitivity,@"allow7B":@([cfg[@"local7B"] isEqual:@"allow"]),
        @"examples":examples,@"flows":ReadFlows(store(@"workflows.json"))};
    NSDictionary *rows=ReadJSON(store(@"inventory.json"))[@"rows"];
    NSDictionary *preferences=ReadJSON(store(@"preferences.json"));
    NSBlockOperation *op=[NSBlockOperation new];
    __weak NSBlockOperation *weakOp=op;
    [op addExecutionBlock:^{
        NSOperation *job=weakOp;
        if(!job||job.cancelled)return;
        NSMutableDictionary *ctx=state.mutableCopy;
        ctx[@"mode"]=@"light";
        NSDictionary *plan=Recommend(query,rows,preferences,rules,ctx);
        BOOL reliable=[plan[@"steps"] count]&&![plan[@"weak"] boolValue]&&(![plan[@"reconsider"] boolValue]||[plan[@"visual"] boolValue]);
        if(!reliable&&![setting isEqual:@"light"]&&!job.cancelled){
            ctx[@"mode"]=setting;
            if(!manual)ctx[@"preview"]=^(NSDictionary *early){
                dispatch_async(dispatch_get_main_queue(),^{
                    if(self->epoch==token&&[self focused]&&trusted()&&[value isEqual:get(self->editor,kAXValueAttribute)]&&
                       self->scopeMark==windowMark(get(self->editor,kAXWindowAttribute))&&![self selection:NO]&&
                       [ReadJSON(store(@"recommendation.json")) isEqual:cfg])[self displayPlan:early value:value];
                });
            };
            ctx[@"worker"]=^NSDictionary *(NSDictionary *req){
                if(job.cancelled||![ReadJSON(store(@"recommendation.json")) isEqual:cfg])return @{};
                if(!req[@"deep"]&&![NSFileManager.defaultManager fileExistsAtPath:store(@"skillwisp-vectors.json")])return @{};
                return localModel(req,job);
            };
            plan=Recommend(query,rows,preferences,rules,ctx);
        }
        if(job.cancelled)return;
        dispatch_async(dispatch_get_main_queue(),^{
            if(self->epoch!=token||!target(self->owner)||!trusted()||![ReadJSON(store(@"recommendation.json")) isEqual:cfg])return;
            if(manual){
                if(self->palette.visible&&[self->originWindow isEqual:get(self->application,kAXFocusedWindowAttribute)]&&
                    self->originMark==windowMark(self->originWindow))[self->palette showPlan:plan];
                return;
            }
            if(![self focused]||![value isEqual:get(self->editor,kAXValueAttribute)]||[self selection:NO]||
               self->scopeMark!=windowMark(get(self->editor,kAXWindowAttribute)))return;
            if(self->choices.count)return; // Never reorder targets under the pointer.
            BOOL weak=[plan[@"weak"] boolValue];
            if(![plan[@"steps"] count]||weak){
                if([sensitivity isEqual:@"quiet"])return;
                NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
                BOOL ask=[setting isEqual:@"smart"]&&[cfg[@"local7B"] isEqual:@"ask"]&&[plan[@"reconsider"] boolValue]&&![defaults boolForKey:@"Notified7B"];
                if(ask){
                    [defaults setBool:YES forKey:@"Notified7B"];self->asking=YES;
                    [self->bubble show:@"本机深度分析？" anchor:bounds(self->group)];[self armDismiss];return;
                }
                if(!weak)return;
                if(![sensitivity isEqual:@"active"]){
                    [self->bubble show:@"看看技能" anchor:bounds(self->group)];[self armDismiss];return;
                }
            }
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
    [self armDismiss];
    if(keys&&handler)RegisterEventHotKey(kVK_Tab,0,(EventHotKeyID){'SWis',1},GetApplicationEventTarget(),0,&tab);
    [panel present:found anchor:rect shortcuts:tab!=NULL];
    NSArray *ids=[found valueForKey:@"id"];
    if(![ids isEqual:lastIDs]){
        lastIDs=ids;center([@[@"event",@"suggest"] arrayByAddingObjectsFromArray:ids]);
    }
}
- (void)pick:(NSInteger)i {
    if(i==-1&&bubble.visible){[self hide:NO];return;}
    if(!trusted()||![self focused]||![scope isEqual:editor]||scopeMark!=windowMark(get(editor,kAXWindowAttribute))){[self hide:YES];return;}
    if(i==-3){
        panel.expanded=!panel.expanded;
        [panel present:choices anchor:bounds(group) shortcuts:tab!=NULL];return;
    }
    if(i==-1){[self hide:NO];return;}
    if(!choices.count||i>=(NSInteger)choices.count||i< -2||(panel.discussion&&i>0))return;
    NSString *before=draft;
    if(![get(editor,kAXValueAttribute) isEqual:before]||![self isComposer:editor]){[self hide:YES];return;}
    NSArray *chosen=i==-2?choices:@[choices[i]];
    NSArray *pending=[choices subarrayWithRange:NSMakeRange(MAX(i,0),choices.count-MAX(i,0))];
    BOOL hold=panel.discussion;
    NSString *line=[before hasSuffix:@"\n"]?[before substringToIndex:before.length-1]:before;
    NSString *prefix=Instruction(chosen,hold);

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
    if(![self focused]||![get(editor,kAXValueAttribute) isEqual:before]||[self selection:NO])return;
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
        [self remember:chosen];
        center([@[@"event",@"accept"] arrayByAddingObjectsFromArray:[chosen valueForKey:@"id"]]);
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
    if(conflict)[menu addItemWithTitle:@"快捷键冲突 · 请在命令中心更换" action:nil keyEquivalent:@""];
    if(editor){
        [self bindContext];
        [menu addItemWithTitle:project?@"重新选择项目…":@"为此输入框选择项目…" action:@selector(selectProject:) keyEquivalent:@""];
        if(memory||project)[menu addItemWithTitle:@"清除步骤和项目上下文" action:@selector(clearContext:) keyEquivalent:@""];
    }
    [menu addItemWithTitle:@"打开命令中心" action:@selector(openCenter:) keyEquivalent:@"o"];
    [menu addItemWithTitle:@"刷新技能目录" action:@selector(refresh:) keyEquivalent:@"r"];
    [menu addItemWithTitle:paused?@"恢复推荐":@"暂停推荐" action:@selector(toggle:) keyEquivalent:@"p"];
    NSMenuItem *k=[menu addItemWithTitle:@"浮条出现时启用 Tab 采纳" action:@selector(keyboard:) keyEquivalent:@""];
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
    palette=[Palette new];bubble=[Capsule new];
    bubble.action=^{[weak bubbleClick];};
    palette.search=^(NSString *q){[weak searchFor:q];};
    palette.closed=^{[weak closeSearch];};
    palette.accept=^(NSArray *items,BOOL hold){[weak acceptSearch:items hold:hold];};
    mouseMonitor=[NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown|NSEventMaskRightMouseDown|NSEventMaskLeftMouseUp handler:^(NSEvent *event){[weak mouse:event];}];
    queue=[NSOperationQueue new];queue.maxConcurrentOperationCount=1;
    examples=ReadJSON(resource(@"Center/assets/examples.json"));
    if(![mode() isEqual:@"light"])dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        localModel(@{@"warm":@YES},nil);
    });
    aliases=ReadJSON(resource(@"Center/assets/intents.json"));
    EventTypeSpec type={kEventClassKeyboard,kEventHotKeyPressed};
    InstallApplicationEventHandler(hot,1,&type,(__bridge void*)self,&handler);
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(activation:) name:NSWorkspaceDidActivateApplicationNotification object:nil];
    [NSTimer scheduledTimerWithTimeInterval:.16 repeats:YES block:^(NSTimer *t){[self tick];}];
    [self refresh:nil];
    if(!trusted()){
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge NSString*)kAXTrustedCheckOptionPrompt:@YES});
    }
    [self tick];
}
- (void)applicationWillTerminate:(NSNotification *)note{if(mouseMonitor)[NSEvent removeMonitor:mouseMonitor];[self detach];}
@end
int main(int argc,const char **argv){
    @autoreleasepool{
        [NSApplication sharedApplication];[NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        static App *app;app=[App new];NSApp.delegate=app;[NSApp run];
        return 0;
    }
}
