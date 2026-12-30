#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#import <ApplicationServices/ApplicationServices.h>
#import "Panel.h"
#import "Palette.h"
#import "Insertion.h"
#import "Catalog.h"
#import "Library.h"
#import <ServiceManagement/ServiceManagement.h>
#import <UserNotifications/UserNotifications.h>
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
    SkillLibrary *library;
    NSDictionary *libraryTarget;
    NSOperationQueue *backend;
    NSInteger snapshotGeneration;
    BOOL lastConflict;
    NSString *lastReason,*lastTrigger,*lastLatency,*modelStatus;
    NSMutableArray *diagnosticLog;
    NSSet *knownIDs;

    Catalog *catalog;
    NSDictionary *localRows;
    NSOperationQueue *warmer;
    NSUInteger knownCount;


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
    NSDictionary *originHit,*managed;
    id managedField;
    NSUInteger managedMark;
    BOOL writing;
    NSMutableArray *panelBatch;
    id mouseMonitor;

}
- (void)unhook {
    if(tab){UnregisterEventHotKey(tab);tab=NULL;}
    if(esc){UnregisterEventHotKey(esc);esc=NULL;}
}
- (void)hide:(BOOL)immediate {
    [queue cancelAllOperations];[self unhook];[wait invalidate];wait=nil;draft=nil;choices=nil;epoch++;
    panelBatch=nil;panel.batch=@[];[panel dismiss:immediate];[bubble dismiss];selected=NO;asking=NO;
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
    managed=nil;managedField=nil;[self hide:YES];editor=nil;group=nil;lastIDs=nil;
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
    if(libraryTarget&&(NSProcessInfo.processInfo.systemUptime-[libraryTarget[@"time"] doubleValue]>300||
        (!target(front)&&![front.bundleIdentifier isEqual:NSBundle.mainBundle.bundleIdentifier])))libraryTarget=nil;
    if(scope&&NSProcessInfo.processInfo.systemUptime-scopeTime>1800)[self clearContext:nil];
    BOOL denied=!trusted();
    if(denied!=needsPermission){
        needsPermission=denied;
        NSString *label=denied?@"skiiil · 请开启辅助功能":@"skiiil · 技能建议";
        status.button.toolTip=label;
        status.button.image=denied?[NSImage imageWithSystemSymbolName:denied?@"lock.trianglebadge.exclamation":@"sparkles.rectangle.stack" accessibilityDescription:label]?:[NSImage imageWithSystemSymbolName:denied?@"lock":@"sparkles" accessibilityDescription:label]:MenuMark();
    }
    if(paused || !target(front) || denied){
        if(denied){libraryTarget=nil;[self clearContext:nil];}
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
        if(![configuration isEqual:cfg]){
            [self hide:YES];configuration=cfg;[self applyAppearance];
        }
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
    if(![(__bridge id)element isEqual:editor]||paused||writing)return;
    if(managed&&![get(editor,kAXValueAttribute) isEqual:managed[@"echo"]]){managed=nil;managedField=nil;}
    [self hide:NO];
    if(!target(owner))return;
    // Avoid discarding the first edit when the event precedes the AX value update.
    NSNumber *count=get(editor,kAXNumberOfCharactersAttribute);
    if(count)observedLength=count.integerValue;
    wait=[NSTimer scheduledTimerWithTimeInterval:MAX(.4,MIN(1.2,([configuration[@"delay"] doubleValue]?:600)/1000)) repeats:NO block:^(NSTimer *t){[self suggest];}];
}
- (void)clearContext:(id)sender {
    if(catalog.project){
        catalog.project=nil;localRows=nil;
        if(!catalog.paused)[catalog start];
    }
    managed=nil;managedField=nil;insertedLength=0;insertedHash=0;memory=nil;scope=nil;project=nil;scopeMark=0;priorHold=NO;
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
    picker.message=@"允许在当前输入框中检查项目清单、AGENTS.md、README.md、DECISIONS.md 并监听 .agents/skills 和 .codex/skills。每份最多 64 KB，项目技能仅在内存保留，不自动执行。";
    if([picker runModal]==NSModalResponseOK){
        project=ProjectHints(picker.URL);catalog.project=picker.URL;localRows=ProjectSkills(picker.URL);
        if(!catalog.paused)[catalog start];
        scopeTime=NSProcessInfo.processInfo.systemUptime;
    }
}
- (void)suggest {
    if(![self focused]||![self isComposer:editor]||[self selection:NO]){[self record:@"焦点或选区已变化"];return;}
    NSNumber *count=get(editor,kAXNumberOfCharactersAttribute);
    if(!count)return;
    observedLength=count.integerValue;
    if(observedLength<=1){lastIDs=nil;insertedLength=0;return;}
    if(observedLength>65537){[self record:@"输入过长"];return;}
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
    if([name isEqual:@"off"]){lastConflict=NO;return;}
    UInt32 modifiers=optionKey|([name isEqual:@"shift"]?shiftKey:[name isEqual:@"control"]?controlKey:0);
    conflict=!handler||RegisterEventHotKey(kVK_Space,modifiers,(EventHotKeyID){'SWis',3},GetApplicationEventTarget(),0,&shortcut)!=noErr;lastConflict=conflict;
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
                return @{@"element":item,@"text":text,@"rect":[NSValue valueWithRect:box],@"window":win,@"range":@(r.location)};
            }
            if((valid&&r.length)||(!valid&&!text&&[item isEqual:editor]))unreadable=YES;
            if(web||(!includePointer&&[item isEqual:editor]))break;
        }
    }
    return unreadable?@{@"unreadable":@YES}:nil;
}
- (void)selectionChanged {
    if(paused||writing||palette.visible||!target(owner))return;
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
// Search only roles and structure, never read chat messages to find the composer.
- (id)uniqueComposer:(id)window {
    if(!window)return nil;
    NSMutableArray *stack=[NSMutableArray arrayWithObject:window];
    id found=nil;
    for(int i=0;stack.count&&i<1400;i++){
        id node=stack.lastObject;[stack removeLastObject];
        NSString *role=get(node,kAXRoleAttribute);
        if([role isEqual:@"AXTextArea"]){
            if([self isComposer:node]){
                if(found)return nil;
                found=node;
            }
        }else if(![@[@"AXStaticText",@"AXLink",@"AXButton",@"AXImage",@"AXTextField"] containsObject:role])
            [stack addObjectsFromArray:get(node,kAXChildrenAttribute)?:@[]];
    }
    return stack.count?nil:found;
}
- (NSDictionary *)ownedFor:(id)field value:(NSString *)value {
    return [managedField isEqual:field]&&[managed[@"echo"] isEqual:value]&&
        managedMark==windowMark(get(field,kAXWindowAttribute))?managed:nil;
}
- (void)invoke {
    if(paused||!target(owner)||!trusted())return;
    if(palette.visible){[palette finish];return;}
    BOOL fromSelection=selected;
    [self hide:YES];
    NSDictionary *hit=[self selection:YES];
    if(fromSelection&&selectionMark!=([hit[@"text"] hash]^[hit[@"range"] hash]^windowMark(hit[@"window"])))hit=nil;
    original=nil;originField=nil;originHit=nil;
    originWindow=get(application,kAXFocusedWindowAttribute);originMark=windowMark(originWindow);
    NSString *query=hit[@"text"];
    NSString *note=@"收藏与最近使用";
    NSRect rect=hit?[hit[@"rect"] rectValue]:bounds(group);
    if(hit||fromSelection){
        note=@"无法读取选区，请重选或直接搜索";
        if(query.length){
            id field=([self focused]&&[self isComposer:editor])?editor:[self uniqueComposer:originWindow];
            id value=get(field,kAXValueAttribute);
            if([value isKindOfClass:NSString.class]&&[value length]<=65536&&[originWindow isEqual:get(field,kAXWindowAttribute)]){
                original=value;originField=field;originHit=hit;
                note=@"已选文字 · 加入当前草稿";
            }else note=@"未找到唯一输入框 · 可复制提示词";
        }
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
    palette.inDraft=[[self ownedFor:originField value:original][@"steps"] valueForKey:@"id"]?:@[];
    [palette openAt:rect rows:rows favorites:stars recent:[NSUserDefaults.standardUserDefaults arrayForKey:@"Recent"]?:@[] note:note];
    if(query.length>=2&&!Sensitive(query))[self analyze:query value:nil manual:YES];
}
- (void)closeSearch {
    [self hide:YES];
    dispatch_async(dispatch_get_main_queue(),^{
        if(!self->palette.visible){self->original=nil;self->originField=nil;self->originWindow=nil;self->originHit=nil;}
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
- (void)offerCopy:(NSArray *)items hold:(BOOL)hold {
    NSAlert *alert=[NSAlert new];alert.messageText=@"无法安全加入草稿";
    alert.informativeText=@"请重新聚焦原输入框再试，或仅复制技能提示词。";
    [alert addButtonWithTitle:@"取消"];[alert addButtonWithTitle:@"复制提示词"];
    if([alert runModal]==NSAlertSecondButtonReturn){
        NSPasteboard *board=NSPasteboard.generalPasteboard;
        [board clearContents];[board setString:Instruction(items,hold) forType:NSPasteboardTypeString];
    }
}
- (void)acceptSearch:(NSArray *)items hold:(BOOL)hold {
    if(!items.count||paused||writing||!target(owner)||!trusted())return;
    if(![originWindow isEqual:get(application,kAXFocusedWindowAttribute)]||originMark!=windowMark(originWindow))return;
    if(!original){[self offerCopy:items hold:hold];return;}
    NSString *snapshot=original;
    id field=originField,window=originWindow;
    NSDictionary *hit=originHit;
    NSUInteger mark=originMark;
    NSInteger token=epoch;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,65*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        if(self->epoch!=token||!target(self->owner)||self->paused||!trusted()||
           ![window isEqual:get(self->application,kAXFocusedWindowAttribute)]||
           ![window isEqual:get(field,kAXWindowAttribute)]||mark!=windowMark(window)||
           ![snapshot isEqual:get(field,kAXValueAttribute)]||![self isComposer:field]){
            NSBeep();return;
        }
        NSString *quote=nil;
        if(hit){
            if(![hit[@"text"] isEqual:get(hit[@"element"],kAXSelectedTextAttribute)]){NSBeep();return;}
            if(![hit[@"element"] isEqual:field]&&![snapshot stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length)
                quote=hit[@"text"];
        }
        if(![get(self->application,kAXFocusedUIElementAttribute) isEqual:field]){
            if(!hit||AXUIElementSetAttributeValue(ax(field),kAXFocusedAttribute,kCFBooleanTrue)!=kAXErrorSuccess){
                [self offerCopy:items hold:hold];return;
            }
            [self tick];
        }
        if(![self->editor isEqual:field]||![self focused]){[self offerCopy:items hold:hold];return;}
        [self bindContext];
        [self insertItems:items pending:items hold:hold before:snapshot quote:quote];
    });
}
- (void)analyze:(NSString *)query value:(NSString *)value manual:(BOOL)manual {
    NSInteger token=epoch;
    lastTrigger=manual?(originHit?@"选中文字":@"主动搜索"):@"输入停顿";
    NSTimeInterval started=NSProcessInfo.processInfo.systemUptime;
    if(Sensitive(query)){[self record:@"敏感内容已跳过"];return;}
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
                if(!req[@"deep"]&&![NSFileManager.defaultManager fileExistsAtPath:store(@"skiiil-vectors-v4.json")])return @{};
                return localModel(req,job);
            };
            plan=Recommend(query,rows,preferences,rules,ctx);
        }
        if(job.cancelled)return;
        dispatch_async(dispatch_get_main_queue(),^{
            if(self->epoch!=token||!target(self->owner)||!trusted()||![ReadJSON(store(@"recommendation.json")) isEqual:cfg])return;
            self->lastLatency=[NSString stringWithFormat:@"%.0f ms",(NSProcessInfo.processInfo.systemUptime-started+(manual?0:([cfg[@"delay"] doubleValue]?:600)/1000))*1000];
            [self record:[plan[@"steps"] count]?[NSString stringWithFormat:@"匹配 %ld 项%@",(long)[plan[@"steps"] count],[plan[@"weak"] boolValue]?@" · 弱提示":@""]:@"未找到明确匹配"];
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
    if(!found.count||writing||![self focused])return;
    if(memory.count&&![plan[@"resume"] boolValue]){
        NSArray *ids=[found valueForKey:@"id"];
        if(![[NSSet setWithArray:memory] intersectsSet:[NSSet setWithArray:ids]]){
            memory=nil;priorHold=NO;
        }
    }
    NSRect rect=bounds(group);if(NSIsEmptyRect(rect))return;
    draft=[value copy];choices=found;panel.limit=[configuration[@"limit"] integerValue]?:3;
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
    if(i>=0&&choices.count>1&&!panel.discussion&&(NSEvent.modifierFlags&NSEventModifierFlagShift)){
        if(!panelBatch)panelBatch=[NSMutableArray new];
        if([panelBatch containsObject:choices[i]])[panelBatch removeObject:choices[i]];
        else [panelBatch addObject:choices[i]];
        panel.batch=[panelBatch valueForKey:@"id"];
        [panel present:choices anchor:bounds(group) shortcuts:tab!=NULL];return;
    }
    NSArray *chosen=i==-2?(panelBatch.count?[panelBatch copy]:choices):@[choices[i]];
    NSArray *pending=i==-2?chosen:[choices subarrayWithRange:NSMakeRange(i,choices.count-i)];
    [self insertItems:chosen pending:pending hold:panel.discussion before:before quote:nil];
}
- (void)insertItems:(NSArray *)items pending:(NSArray *)pending hold:(BOOL)hold before:(NSString *)before quote:(NSString *)quote {
    if(writing||![self focused]||!trusted())return;
    NSArray *allowed=AllowedSkills(ReadJSON(store(@"inventory.json"))[@"rows"],ReadJSON(store(@"preferences.json")));
    for(NSDictionary *item in items){
        NSUInteger idx=[[allowed valueForKey:@"id"] indexOfObject:item[@"id"]];
        if(idx==NSNotFound||[item[@"ambiguous"] boolValue]!=[allowed[idx][@"ambiguous"] boolValue]){
            [self hide:YES];[bubble show:@"请重新选择技能" anchor:bounds(group)];[self armDismiss];return;
        }
    }
    id field=editor,window=get(editor,kAXWindowAttribute);
    NSUInteger mark=scopeMark;
    BOOL (^valid)(void)=^BOOL{
        return trusted()&&[self focused]&&[field isEqual:self->editor]&&
            [window isEqual:get(field,kAXWindowAttribute)]&&windowMark(window)==mark;
    };
    if(!valid()||![before isEqual:get(field,kAXValueAttribute)])return;
    NSDictionary *owned=[self ownedFor:field value:before];
    hold=hold||[before rangeOfString:@"先讨论|只讨论|先探讨|不改代码|先别做" options:NSRegularExpressionSearch].location!=NSNotFound;
    NSDictionary *edit=PlanInsertion(before,quote,items,hold,owned,YES);
    [self hide:YES];
    if(!edit){[self offerCopy:items hold:hold];return;}
    if([edit[@"unchanged"] boolValue]){[bubble show:@"已在草稿中" anchor:bounds(group)];[self armDismiss];return;}
    writing=YES;
    BOOL ok=ApplyInsertion(field,owner.processIdentifier,edit,^BOOL{
        return valid()&&[before isEqual:get(field,kAXValueAttribute)];
    });
    if(!ok){writing=NO;[self record:@"目标或选区无法确认"];[self offerCopy:items hold:hold];return;}
    // Never retry an unverified write, even if the editor is late.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,160*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        self->writing=NO;
        if(!valid())return;
        NSString *echo=get(field,kAXValueAttribute),*expected=edit[@"echo"];
        if(![echo isEqual:expected]&&![echo isEqual:[expected stringByAppendingString:@"\n"]]&&
           !([expected hasSuffix:@"\n"]&&[expected isEqual:[echo stringByAppendingString:@"\n"]])){
            self->managed=nil;[self->bubble show:@"请核对草稿" anchor:bounds(self->group)];[self armDismiss];return;
        }
        [self bindContext];
        self->observedLength=[get(field,kAXNumberOfCharactersAttribute) integerValue];
        self->managed=@{@"prefix":edit[@"prefix"],@"steps":edit[@"steps"],@"echo":echo,@"hold":edit[@"hold"]};
        self->managedField=field;self->managedMark=mark;
        self->insertedLength=echo.length;self->insertedHash=echo.hash;
        BOOL adding=[edit[@"added"] count]>0;
        self->memory=[(adding?pending:edit[@"steps"]) valueForKey:@"id"];
        self->priorHold=[edit[@"hold"] boolValue];
        [self record:adding?@"草稿已核对":@"已移除自动插入项"];
        if(self->library.window.visible)[self captureComposer];
        if(adding){
            [self remember:items];
            center([@[@"event",@"accept"] arrayByAddingObjectsFromArray:edit[@"added"]]);
        }
        [self->bubble show:adding?@"✓ 已加入":@"✓ 已移除" anchor:bounds(self->group)];
        [self armDismiss];NSInteger token=self->epoch;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,850*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            if(token==self->epoch)[self hide:NO];
        });
    });
}
- (void)activation:(NSNotification *)note {
    if(!target(NSWorkspace.sharedWorkspace.frontmostApplication)){
        if(NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier!=NSProcessInfo.processInfo.processIdentifier)libraryTarget=nil;
        [self detach];owner=nil;application=nil;
    }
    else [self tick];
}
- (void)toggle:(id)sender {
    libraryTarget=nil;[self clearContext:nil];paused=!paused;[NSUserDefaults.standardUserDefaults setBool:paused forKey:@"Paused"];[self detach];[self tick];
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
- (void)loadLibrary{
    if(!library)return;
    NSInteger revision=++snapshotGeneration;
    [backend addOperationWithBlock:^{
        NSDictionary *data=commandResult(@[@"native"]);
        dispatch_async(dispatch_get_main_queue(),^{
            if(revision!=self->snapshotGeneration)return;
            [self supply:data];
        });
    }];
}
- (void)supply:(NSDictionary *)data{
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
    NSArray *available=AllowedSkills(data[@"rows"],@{});
    NSArray *ids=[available valueForKey:@"id"];
    for(NSString *k in data[@"rows"]){
        NSDictionary *entry=data[@"rows"][k];
        if(![entry[@"kind"] isEqual:@"技能"]||[@[@"已移除",@"已停用"] containsObject:entry[@"status"]])continue;
        NSUInteger index=[ids indexOfObject:k];
        NSMutableDictionary *r=entry.mutableCopy;
        r[@"usable"]=@(index!=NSNotFound&&![entry[@"status"] isEqual:@"本地文件"]);
        if(index!=NSNotFound)r[@"ambiguous"]=available[index][@"ambiguous"];
        r[@"new"]=@([data[@"health"][@"new"] containsObject:k]);
        [rows addObject:r];
    }
    for(NSDictionary *item in localRows.allValues)if(!data[@"rows"][item[@"id"]]){
        NSMutableDictionary *r=item.mutableCopy;r[@"usable"]=@NO;[rows addObject:r];
    }
    NSArray *top=@[@"grill-me",@"imagegen",@"impeccable",@"code-review",@"prototype",@"spreadsheets"];
    [rows sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){
        NSUInteger i=[top indexOfObject:ShortName(a[@"id"]).lowercaseString],j=[top indexOfObject:ShortName(b[@"id"]).lowercaseString];
        return i==j?[a[@"title"] localizedStandardCompare:b[@"title"]]:[@(i) compare:@(j)];
    }];
    NSDate *last=[NSDate dateWithTimeIntervalSince1970:[data[@"updated"] doubleValue]];
    NSString *time=data[@"updated"]?[NSDateFormatter localizedStringFromDate:last dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterMediumStyle]:@"尚未同步";
    NSMutableArray *details=[@[
        @[@"辅助功能",library.connection],@[@"自动推荐",paused?@"已暂停":@"已开启"],
        @[@"Codex 输入框",libraryTarget?@"已记录原窗口":@"等待聚焦"],
        @[@"技能目录",catalog.state?:@"等待初始化"],@[@"上次有效同步",time],
        @[@"全局可推荐",[@(knownCount) stringValue]],@[@"向量模型",modelStatus?:@"尚未检测"],
        @[@"本机 7B",[[settings objectForKey:@"mode"] isEqual:@"deep"]?@"按需分析":[settings[@"mode"] isEqual:@"light"]?@"已关闭":[settings[@"local7B"] isEqual:@"allow"]?@"允许按需复核":@"未启用"],
        @[@"快捷键",[settings[@"shortcut"] isEqual:@"off"]?@"已关闭":lastConflict?@"检测到冲突":@"Codex 前台生效"],
        @[@"最近一次判断",lastReason?:@"暂无记录"],@[@"触发方式",lastTrigger?:@"—"],
        @[@"耗时",lastLatency?:@"—"],@[@"近期事件"]
    ] mutableCopy];
    if(diagnosticLog.count)[details addObjectsFromArray:diagnosticLog];
    library.diagnostics=details;
    [library loadRows:rows favorites:saved];
}
- (void)nativeCommand:(NSString *)key value:(NSString *)value{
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
            NSAlert *a=[NSAlert new];a.messageText=@"允许本机 7B 复核？";a.informativeText=@"疑难任务的部分输入和候选技能会交给这台 Mac 上的 Ollama。";
            [a addButtonWithTitle:@"允许本机分析"];[a addButtonWithTitle:@"取消"];
            if([a runModal]!=NSAlertFirstButtonReturn){[self loadLibrary];return;}
        }
        if([key isEqual:@"notify"]&&on){
            [UNUserNotificationCenter.currentNotificationCenter requestAuthorizationWithOptions:UNAuthorizationOptionAlert completionHandler:^(BOOL allowed,NSError *error){
                if(!allowed)dispatch_async(dispatch_get_main_queue(),^{[self nativeCommand:@"notify" value:@"off"];});
            }];
        }
        BOOL rule=[@[@"prefer",@"mute",@"reset",@"save",@"unstar"] containsObject:key];
        NSArray *args=rule?@[key,value]:@[@"setting",key,value];
        [backend addOperationWithBlock:^{
            NSDictionary *result=commandResult(args);
            dispatch_async(dispatch_get_main_queue(),^{
                if(!result){[self record:@"设置未保存"];NSBeep();}
                self->configuration=ReadJSON(store(@"recommendation.json"));
                [self applyAppearance];
                if([key isEqual:@"mode"]){[self->warmer cancelAllOperations];[self updated:YES];}
                [self loadLibrary];
            });
        }];
        return;
    }
    [self loadLibrary];
}
- (void)applyAppearance{
    NSString *theme=configuration[@"theme"];
    NSApp.appearance=[theme isEqual:@"dark"]?[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]:
        [theme isEqual:@"light"]?[NSAppearance appearanceNamed:NSAppearanceNameAqua]:nil;
    [NSUserDefaults.standardUserDefaults setBool:[configuration[@"reduce"] isEqual:@"on"] forKey:@"ReduceMotion"];
}
- (void)captureComposer{
    if(![self focused]||![self isComposer:editor]||!trusted())return;
    id window=get(editor,kAXWindowAttribute),value=get(editor,kAXValueAttribute);
    if(!window||![value isKindOfClass:NSString.class]||[value length]>65536)return;
    libraryTarget=@{@"owner":owner,@"field":editor,@"window":window,@"mark":@(windowMark(window)),@"draft":value,
        @"owned":[self ownedFor:editor value:value]?:@{},@"time":@(NSProcessInfo.processInfo.systemUptime)};
}
- (void)returnToComposer:(NSArray *)items {
    NSDictionary *dest=libraryTarget;
    NSRunningApplication *app=dest[@"owner"];
    BOOL hold=priorHold||[dest[@"draft"] rangeOfString:@"先讨论|只讨论|先探讨|不改代码|先别做" options:NSRegularExpressionSearch].location!=NSNotFound;
    if(!dest||!trusted()||paused||app.terminated||NSProcessInfo.processInfo.systemUptime-[dest[@"time"] doubleValue]>300){
        if(items)[self offerCopy:items hold:hold];else NSBeep();
        return;
    }
    BOOL close=![configuration[@"keepOpen"] isEqual:@"on"];
    if(close)[library.window orderOut:nil];
    if(@available(macOS 14,*))[app activateWithOptions:0];else [app activateWithOptions:NSApplicationActivateAllWindows];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,160*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        [self tick];
        id field=dest[@"field"];
        if(!target(app)||![self focused]||![self->editor isEqual:field]||
           ![get(field,kAXWindowAttribute) isEqual:dest[@"window"]]||
           [dest[@"mark"] unsignedIntegerValue]!=windowMark(dest[@"window"])||
           ![get(field,kAXValueAttribute) isEqual:dest[@"draft"]]){
            [self record:@"目标变化，停止插入"];
            if(items)[self offerCopy:items hold:hold];return;
        }
        [self bindContext];
        self->managed=dest[@"owned"];self->managedField=field;self->managedMark=self->scopeMark;
        if(items)[self insertItems:items pending:items hold:hold before:dest[@"draft"] quote:nil];
        else [self selectProject:nil];
    });
}
- (void)showLibrary:(NSString *)page{
    if(!library){
        library=[SkillLibrary new];__weak App *weak=self;
        library.command=^(NSString *key,NSString *value){[weak nativeCommand:key value:value];};
        library.favorite=^(NSString *key,BOOL save){[weak nativeCommand:save?@"save":@"unstar" value:key];};
        library.reloadCatalog=^{[weak refresh:nil];};
        library.useSkills=^(NSArray *rows){[weak returnToComposer:rows];};
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(libraryClosed:) name:NSWindowWillCloseNotification object:library.window];
    }
    if(target(owner)){libraryTarget=nil;[self captureComposer];}
    if(!libraryTarget&&trusted()&&!paused&&target(NSWorkspace.sharedWorkspace.frontmostApplication)){
        [self tick];[self captureComposer];
    }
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


- (void)refresh:(id)sender {[catalog refresh];}
- (void)pauseWatch:(id)sender {
    BOOL resume=catalog.paused;
    [NSUserDefaults.standardUserDefaults setBool:!resume forKey:@"WatchPaused"];
    if(resume)[catalog start];else [catalog stop];
}
- (void)updated:(BOOL)ok {
    if(catalog.project)localRows=ProjectSkills(catalog.project);
    if(!ok){[self record:@"目录同步失败，保留上次快照"];[self loadLibrary];return;}
    NSDictionary *rows=ReadJSON(store(@"inventory.json"))[@"rows"];
    NSArray *allowed=AllowedSkills(rows,ReadJSON(store(@"preferences.json")));
    knownCount=allowed.count;
    NSMutableSet *ids=[NSMutableSet setWithArray:[allowed valueForKey:@"id"]];
    if(knownIDs){
        NSMutableSet *added=ids.mutableCopy;[added minusSet:knownIDs];
        if(added.count&&[ReadJSON(store(@"recommendation.json"))[@"notify"] isEqual:@"on"]){
            UNMutableNotificationContent *c=[UNMutableNotificationContent new];
            c.title=@"skiiil · 技能库已更新";c.body=[NSString stringWithFormat:@"新增 %ld 项技能",(long)added.count];
            [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:[UNNotificationRequest requestWithIdentifier:@"catalog" content:c trigger:nil] withCompletionHandler:nil];
        }
    }
    knownIDs=ids;[self loadLibrary];
    [warmer cancelAllOperations];
    if([mode() isEqual:@"light"]){modelStatus=@"轻量模式 · 已停用";[self loadLibrary];return;}
    modelStatus=@"正在检查";
    NSBlockOperation *op=[NSBlockOperation new];__weak NSBlockOperation *weakJob=op;
    [op addExecutionBlock:^{
        NSOperation *job=weakJob;if(!job||job.cancelled||[mode() isEqual:@"light"])return;
        NSDictionary *result=localModel(@{@"warm":@YES},job);
        dispatch_async(dispatch_get_main_queue(),^{
            if(job.cancelled)return;
            self->modelStatus=[result[@"ready"] boolValue]?@"本机向量索引就绪":@"使用系统语义或规则";
            [self loadLibrary];
        });
    }];
    [warmer addOperation:op];
}
- (void)setupCatalog{
    catalog=[Catalog new];catalog.script=resource(@"Center/scripts/assistant.py");
    catalog.roots=[@[@"~/.codex/skills",@"~/.agents/skills",@"~/.codex/plugins/cache",@"~/.codex/config.toml"] valueForKey:@"stringByExpandingTildeInPath"];
    __weak App *weak=self;
    catalog.onStatus=^(NSString *state){[weak loadLibrary];};
    catalog.onUpdate=^(BOOL ok){[weak updated:ok];};
    NSArray *existing=AllowedSkills(ReadJSON(store(@"inventory.json"))[@"rows"],ReadJSON(store(@"preferences.json")));
    knownCount=existing.count;
    if(knownCount)knownIDs=[NSSet setWithArray:[existing valueForKey:@"id"]];
    if([NSUserDefaults.standardUserDefaults boolForKey:@"WatchPaused"])[catalog stop];
    else [catalog start];
}

- (void)menuNeedsUpdate:(NSMenu *)menu{
    [menu removeAllItems];
    NSString *label=!trusted()?@"等待辅助功能授权":paused?@"已暂停":editor?@"已连接输入框":@"等待 Codex 输入";
    [menu addItemWithTitle:[@"skiiil  ·  " stringByAppendingString:label] action:nil keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    if(!trusted())[menu addItemWithTitle:@"打开辅助功能设置…" action:@selector(authorize:) keyEquivalent:@""];
    [menu addItemWithTitle:[NSString stringWithFormat:@"技能%@ · %ld 项可推荐",catalog.state?:@"初始化",(long)knownCount] action:nil keyEquivalent:@""];
    if(lastConflict)[menu addItemWithTitle:@"快捷键冲突 · 请在设置中更换" action:nil keyEquivalent:@""];
    [menu addItemWithTitle:@"技能库" action:@selector(openCenter:) keyEquivalent:@"o"];
    NSString *hint=@{@"option":@"⌥ Space",@"control":@"⌃ ⌥ Space",@"shift":@"⇧ ⌥ Space",@"off":@""}[configuration[@"shortcut"]?:@"option"];
    [menu addItemWithTitle:[@"快速搜索    " stringByAppendingString:hint?:@""] action:@selector(quick:) keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:paused?@"恢复推荐":@"暂停推荐" action:@selector(toggle:) keyEquivalent:@"p"];
    [menu addItemWithTitle:@"刷新技能目录" action:@selector(refresh:) keyEquivalent:@"r"];
    [menu addItemWithTitle:@"设置…" action:@selector(settings:) keyEquivalent:@","];
    [menu addItemWithTitle:@"关于 skiiil" action:@selector(about:) keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"退出 skiiil" action:@selector(terminate:) keyEquivalent:@"q"];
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
    backend=[NSOperationQueue new];backend.maxConcurrentOperationCount=1;
    configuration=ReadJSON(store(@"recommendation.json"));[self applyAppearance];
    warmer=[NSOperationQueue new];warmer.maxConcurrentOperationCount=1;
    aliases=ReadJSON(resource(@"Center/assets/intents.json"));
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
- (void)applicationWillTerminate:(NSNotification *)note{[catalog stop];[warmer cancelAllOperations];if(mouseMonitor)[NSEvent removeMonitor:mouseMonitor];[self detach];}
@end
int main(int argc,const char **argv){
    @autoreleasepool{
        [NSApplication sharedApplication];[NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        static App *app;app=[App new];NSApp.delegate=app;[NSApp run];
        return 0;
    }
}
