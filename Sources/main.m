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
    NSDictionary *aliases;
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
    [self unhook];[wait invalidate];wait=nil;draft=nil;choices=nil;epoch++;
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
    if([get(editor,kAXNumberOfCharactersAttribute) integerValue]<=1){lastIDs=nil;ignored=NO;return;}
    if(ignored)return;
    wait=[NSTimer scheduledTimerWithTimeInterval:.8 repeats:NO block:^(NSTimer *t){[self suggest];}];
}
- (void)suggest {
    if(![self focused]||![self isComposer:editor])return;
    NSInteger length=[get(editor,kAXNumberOfCharactersAttribute) integerValue];
    if(length<4||length>4096)return;
    NSString *value=get(editor,kAXValueAttribute);
    if(![value isKindOfClass:NSString.class]||value.length>4096)return;
    NSDictionary *rows=ReadJSON(store(@"inventory.json"))[@"rows"];
    NSArray *found=Matches(value,rows,ReadJSON(store(@"preferences.json")),aliases);
    if(!found.count||![self focused])return;
    NSRect rect=bounds(group);if(NSIsEmptyRect(rect))return;
    draft=[value copy];choices=found;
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
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,15*NSEC_PER_SEC),dispatch_get_main_queue(),^{if(self->epoch==token)[self hide:NO];});
}
- (void)pick:(NSInteger)i {
    if(![self focused]){[self hide:YES];return;}
    if(i<0){ignored=YES;[self hide:NO];return;}
    if(i>=(NSInteger)choices.count)return;
    NSString *before=draft,*key=choices[i][@"id"];
    if(![get(editor,kAXValueAttribute) isEqual:before]||![self isComposer:editor]){[self hide:YES];return;}
    NSString *line=[before hasSuffix:@"\n"]?[before substringToIndex:before.length-1]:before;
    NSString *prefix=[NSString stringWithFormat:@"请使用技能「%@」协助我。",key];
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
    if(error==kAXErrorSuccess && [self focused]){
        NSString *echo=get(editor,kAXValueAttribute);
        if([echo isEqual:updated]||[echo isEqual:[updated stringByAppendingString:@"\n"]]){
            center(@[@"event",@"accept",key]);return;
        }
    }
    NSBeep();
}
- (void)activation:(NSNotification *)note {
    if(!target(NSWorkspace.sharedWorkspace.frontmostApplication)){[self detach];owner=nil;application=nil;}
    else [self tick];
}
- (void)toggle:(id)sender {
    paused=!paused;[NSUserDefaults.standardUserDefaults setBool:paused forKey:@"Paused"];[self detach];[self tick];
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
