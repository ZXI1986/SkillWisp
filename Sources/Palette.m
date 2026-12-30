#import "Palette.h"
#import "Match.h"
#import <QuartzCore/QuartzCore.h>

BOOL Hovering(NSWindow *w){
    return w.visible&&NSPointInRect(NSEvent.mouseLocation,w.frame);
}
static NSRect position(NSRect anchor,NSSize size){
    NSPoint mid=NSMakePoint(NSMidX(anchor),NSMaxY(NSScreen.screens.firstObject.frame)-NSMidY(anchor));
    if(NSIsEmptyRect(anchor))mid=NSEvent.mouseLocation;
    NSScreen *screen=NSScreen.mainScreen;
    for(NSScreen *s in NSScreen.screens)if(NSPointInRect(mid,s.frame)){screen=s;break;}
    NSRect safe=NSInsetRect(screen.visibleFrame,12,12);
    CGFloat x=mid.x-size.width/2,y=mid.y+anchor.size.height/2+9;
    if(y+size.height>NSMaxY(safe))y=mid.y-anchor.size.height/2-9-size.height;
    x=MAX(NSMinX(safe),MIN(x,NSMaxX(safe)-size.width));
    y=MAX(NSMinY(safe),MIN(y,NSMaxY(safe)-size.height));
    return NSMakeRect(round(x),round(y),size.width,size.height);
}
static NSView *surface(NSPanel *p,CGFloat radius){
    p.opaque=NO;p.backgroundColor=NSColor.clearColor;p.hasShadow=YES;p.level=NSFloatingWindowLevel;
    p.collectionBehavior=NSWindowCollectionBehaviorCanJoinAllSpaces|NSWindowCollectionBehaviorFullScreenAuxiliary;
    p.hidesOnDeactivate=NO;p.releasedWhenClosed=NO;
    NSRect bounds=NSMakeRect(0,0,p.frame.size.width,p.frame.size.height);
    NSView *body=[[NSView alloc]initWithFrame:bounds];
    body.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
    if(@available(macOS 26,*)){
        NSGlassEffectView *glass=[[NSGlassEffectView alloc]initWithFrame:bounds];
        glass.cornerRadius=radius;glass.contentView=body;p.contentView=glass;return body;
    }
#endif
    NSVisualEffectView *v=[[NSVisualEffectView alloc]initWithFrame:bounds];
    v.material=NSVisualEffectMaterialPopover;v.state=NSVisualEffectStateActive;
    v.wantsLayer=YES;v.layer.cornerRadius=radius;v.layer.masksToBounds=YES;
    [v addSubview:body];p.contentView=v;return body;
}
static void appear(NSPanel *p,NSRect r){
    BOOL first=!p.visible;
    BOOL move=first&&!NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion&&![NSUserDefaults.standardUserDefaults boolForKey:@"ReduceMotion"];
    [p setFrame:move?NSOffsetRect(r,0,-8):r display:YES];
    if(first)p.alphaValue=0;
    [p orderFrontRegardless];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c){
        c.duration=move?.38:.14;
        c.timingFunction=[CAMediaTimingFunction functionWithControlPoints:.16 :1.0 :.22 :1.0];
        [p.animator setAlphaValue:1];
        [p.animator setFrame:r display:YES];
    } completionHandler:nil];
}
@interface DraggableBubbleButton : NSButton
@property(copy) void (^onDragged)(void);
@property(copy) void (^onReset)(void);
@end
@implementation DraggableBubbleButton
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)mouseDown:(NSEvent *)event {
    NSWindow *win = self.window;
    if (!win) return;
    NSPoint startMouse = NSEvent.mouseLocation;
    NSPoint startOrigin = win.frame.origin;
    __block BOOL moved = NO;
    [win trackEventsMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp
                         timeout:NSEventDurationForever
                            mode:NSEventTrackingRunLoopMode
                         handler:^(NSEvent *e, BOOL *stop) {
        if (!e || e.type == NSEventTypeLeftMouseUp) {
            *stop = YES;
            return;
        }
        NSPoint cur = NSEvent.mouseLocation;
        CGFloat dx = cur.x - startMouse.x;
        CGFloat dy = cur.y - startMouse.y;
        if (moved || hypot(dx, dy) >= 3.0) {
            moved = YES;
            [win setFrameOrigin:NSMakePoint(round(startOrigin.x + dx), round(startOrigin.y + dy))];
        }
    }];
    if (moved) {
        if (_onDragged) _onDragged();
        return;
    }
    if (self.target && self.action) {
        [NSApp sendAction:self.action to:self.target from:self];
    }
}
- (void)rightMouseDown:(NSEvent *)event {
    NSMenu *m = [NSMenu new];
    NSMenuItem *item = [m addItemWithTitle:@"恢复默认位置" action:@selector(resetPos:) keyEquivalent:@""];
    item.target = self;
    [NSMenu popUpContextMenu:m withEvent:event forView:self];
}
- (void)resetPos:(id)sender { if (_onReset) _onReset(); }
@end

@implementation Capsule {
    DraggableBubbleButton *button;
    NSUInteger generation;
    NSRect baseFrame, lastAnchor;
}
- (instancetype)init{
    if((self=[super initWithContentRect:NSMakeRect(0,0,136,36) styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO])){
        self.movableByWindowBackground=NO;
        NSView *body=surface(self,18);
        button=[[DraggableBubbleButton alloc]initWithFrame:NSInsetRect(body.bounds,10,0)];
        button.title=@"";button.target=self;button.action=@selector(clicked:);
        button.bordered=NO;button.font=[NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
        button.image=[NSImage imageWithSystemSymbolName:@"sparkles" accessibilityDescription:nil];
        button.imagePosition=NSImageLeading;button.contentTintColor=NSColor.controlAccentColor;
        __weak Capsule *weakSelf=self;
        button.onDragged=^{
            Capsule *c=weakSelf;if(!c)return;
            NSUserDefaults *ud=NSUserDefaults.standardUserDefaults;
            [ud setBool:YES forKey:@"BubbleHasCustomOffset"];
            [ud setDouble:c.frame.origin.x-c->baseFrame.origin.x forKey:@"BubbleOffsetX"];
            [ud setDouble:c.frame.origin.y-c->baseFrame.origin.y forKey:@"BubbleOffsetY"];
        };
        button.onReset=^{
            Capsule *c=weakSelf;if(!c)return;
            NSUserDefaults *ud=NSUserDefaults.standardUserDefaults;
            [ud removeObjectForKey:@"BubbleHasCustomOffset"];
            [ud removeObjectForKey:@"BubbleOffsetX"];
            [ud removeObjectForKey:@"BubbleOffsetY"];
            if(c.visible&&!NSIsEmptyRect(c->lastAnchor)){
                [c setFrame:c->baseFrame display:YES animate:YES];
            }
        };
        [body addSubview:button];
    }return self;
}
- (BOOL)canBecomeKeyWindow{return NO;}
- (void)clicked:(id)sender{if(_action)_action();}
static NSRect positionBubble(NSRect anchor,NSSize size){
    if(NSIsEmptyRect(anchor))return position(anchor,size);
    CGFloat screenTop=NSMaxY(NSScreen.screens.firstObject.frame);
    NSRect parent=NSMakeRect(anchor.origin.x,screenTop-NSMaxY(anchor),anchor.size.width,anchor.size.height);
    NSScreen *screen=NSScreen.mainScreen;
    for(NSScreen *s in NSScreen.screens)if(NSPointInRect(NSMakePoint(NSMidX(parent),NSMidY(parent)),s.frame)){screen=s;break;}
    NSRect safe=NSInsetRect(screen.visibleFrame,12,12);
    // 避让输入框正上方（系统斜杠/美元补全选取栏区域）：优先放输入框右下方，下方无空间时放到右上角高位
    CGFloat x=NSMaxX(parent)-size.width;
    CGFloat y=NSMinY(parent)-size.height-8;
    if(y<NSMinY(safe)){
        y=NSMaxY(parent)+60;
    }
    x=MAX(NSMinX(safe),MIN(x,NSMaxX(safe)-size.width));
    y=MAX(NSMinY(safe),MIN(y,NSMaxY(safe)-size.height));
    return NSMakeRect(round(x),round(y),size.width,size.height);
}
- (void)show:(NSString *)label anchor:(NSRect)anchor{
    generation++;lastAnchor=anchor;
    button.title=[@"  " stringByAppendingString:label];
    CGFloat needed=MAX(136,ceil([button.title sizeWithAttributes:@{NSFontAttributeName:button.font}].width)+48);
    NSRect f=self.frame;f.size.width=MIN(240,needed);
    button.frame=NSMakeRect(10,0,f.size.width-20,f.size.height);
    baseFrame=positionBubble(anchor,f.size);
    NSRect dest=baseFrame;
    NSUserDefaults *ud=NSUserDefaults.standardUserDefaults;
    if([ud boolForKey:@"BubbleHasCustomOffset"]){
        CGFloat dx=[ud doubleForKey:@"BubbleOffsetX"],dy=[ud doubleForKey:@"BubbleOffsetY"];
        NSPoint shifted=NSMakePoint(baseFrame.origin.x+dx,baseFrame.origin.y+dy);
        NSScreen *screen=NSScreen.mainScreen;
        for(NSScreen *s in NSScreen.screens)if(NSPointInRect(NSMakePoint(shifted.x+f.size.width/2,shifted.y+f.size.height/2),s.frame)){screen=s;break;}
        NSRect safe=NSInsetRect(screen.visibleFrame,12,12);
        dest=NSMakeRect(round(MAX(NSMinX(safe),MIN(shifted.x,NSMaxX(safe)-f.size.width))),
                        round(MAX(NSMinY(safe),MIN(shifted.y,NSMaxY(safe)-f.size.height))),
                        f.size.width,f.size.height);
    }
    self.ignoresMouseEvents=NO;appear(self,dest);
}
- (void)dismiss{
    if(!self.visible||self.ignoresMouseEvents)return;
    NSUInteger token=++generation;self.ignoresMouseEvents=YES;
    BOOL reduce=NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion||[NSUserDefaults.standardUserDefaults boolForKey:@"ReduceMotion"];
    NSRect endFrame=reduce?self.frame:NSOffsetRect(self.frame,0,-5);
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c){
        c.duration=reduce?.10:.22;
        c.timingFunction=[CAMediaTimingFunction functionWithControlPoints:.25 :.1 :.25 :1.0];
        [self.animator setAlphaValue:0];
        if(!reduce)[self.animator setFrame:endFrame display:YES];
    } completionHandler:^{if(self->generation==token)[self orderOut:nil];}];
}
@end

static NSTextField *label(NSView *body,NSRect frame,CGFloat size){
    NSTextField *l=[NSTextField labelWithString:@""];
    l.frame=frame;l.font=[NSFont systemFontOfSize:size];l.textColor=NSColor.secondaryLabelColor;
    l.lineBreakMode=NSLineBreakByTruncatingTail;l.maximumNumberOfLines=1;[body addSubview:l];return l;
}
@implementation Palette {
    NSSearchField *field;
    NSTextField *headline,*footer;
    NSArray *pool,*favorites,*recent,*buttons,*titles,*subtitles,*badges,*items;
    NSDictionary *plan;
    NSMutableArray *batch;
    BOOL batchHold;
    NSString *hint;
    BOOL copyOnly;
    NSInteger cursor;
    BOOL finishing,interacted;
}
- (BOOL)canBecomeKeyWindow{return YES;}
- (BOOL)canBecomeMainWindow{return NO;}
- (instancetype)init {
    if((self=[super initWithContentRect:NSMakeRect(0,0,486,382) styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO])){
        NSView *body=surface(self,24);self.delegate=self;
        field=[[NSSearchField alloc]initWithFrame:NSMakeRect(17,330,452,35)];
        field.controlSize=NSControlSizeLarge;field.font=[NSFont systemFontOfSize:16];
        field.placeholderString=@"描述一下任务，或搜索技能";field.delegate=self;
        field.sendsSearchStringImmediately=YES;[body addSubview:field];
        headline=label(body,NSMakeRect(23,301,440,19),12);
        footer=label(body,NSMakeRect(23,11,442,18),12);
        NSMutableArray *bs=[NSMutableArray array],*ts=[NSMutableArray array],*ss=[NSMutableArray array],*ks=[NSMutableArray array];
        for(int i=0;i<6;i++){
            CGFloat y=253-43*i;
            NSButton *b=[NSButton buttonWithTitle:@"" target:self action:@selector(clicked:)];
            b.tag=i;b.bordered=NO;b.frame=NSMakeRect(11,y,464,43);b.wantsLayer=YES;b.layer.cornerRadius=11;
            b.focusRingType=NSFocusRingTypeNone;
            NSTextField *t=label(body,NSMakeRect(24,y+21,303,18),14);t.textColor=NSColor.labelColor;
            [ts addObject:t];[ss addObject:label(body,NSMakeRect(24,y+4,437,16),11)];
            NSTextField *k=label(body,NSMakeRect(315,y+21,144,17),12);k.alignment=NSTextAlignmentRight;
            [ks addObject:k];[bs addObject:b];[body addSubview:b];
        }
        buttons=bs;titles=ts;subtitles=ss;badges=ks;
    }return self;
}
- (void)paint{
    for(NSInteger i=0;i<6;i++){
        NSButton *b=buttons[i];NSTextField *t=titles[i],*s=subtitles[i],*k=badges[i];
        b.hidden=t.hidden=s.hidden=k.hidden=i>=(NSInteger)items.count;
        if(b.hidden)continue;
        NSArray *steps=items[i][@"steps"];NSDictionary *r=steps.firstObject;
        t.stringValue=steps.count>1?@"采纳完整流程":r[@"title"];
        k.stringValue=steps.count>1?[NSString stringWithFormat:@"%lu 步",(unsigned long)steps.count]:Instruction(@[r],NO);
        s.stringValue=steps.count>1?[[steps valueForKey:@"title"] componentsJoinedByString:@" → "]:items[i][@"reason"];
        if(steps.count==1&&([_inDraft containsObject:r[@"id"]]||[[batch valueForKey:@"id"] containsObject:r[@"id"]]))
            t.stringValue=[@"✓  " stringByAppendingString:t.stringValue];
        b.toolTip=r[@"id"];
        b.layer.backgroundColor=[NSColor.controlAccentColor colorWithAlphaComponent:cursor==i?.14:0].CGColor;
        [b setAccessibilityLabel:[NSString stringWithFormat:@"%@ %@",t.stringValue,k.stringValue]];
    }
    footer.stringValue=batch.count?[NSString stringWithFormat:@"已选 %ld 项      ↩ 加入草稿      esc 取消",(long)batch.count]:items.count?(copyOnly?@"↑ ↓  选择       ↩  仅复制提示词       esc  关闭":@"↑ ↓  选择       ↩  加入草稿       esc  关闭"):@"没有匹配结果，试试技能名或换个说法";
}
- (void)render{
    NSString *q=[field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    if([q hasPrefix:@"$"])q=[q substringFromIndex:1];
    NSMutableArray *out=[NSMutableArray array];NSMutableSet *seen=[NSMutableSet set];
    void (^add)(NSDictionary *,NSString *)=^(NSDictionary *r,NSString *why){
        if(!r||out.count>=6||[seen containsObject:r[@"id"]])return;
        [seen addObject:r[@"id"]];
        [out addObject:@{@"steps":@[r],@"reason":why,@"hold":plan[@"hold"]?:@NO}];
    };
    NSArray *steps=plan[@"steps"];
    BOOL hold=[plan[@"hold"] boolValue];
    if(steps.count>1)[out addObject:plan];
    for(NSDictionary *r in steps){add(r,Reason(r));if(hold)break;}
    if(!q.length&&!hold){
        for(NSArray *ids in @[favorites,recent])for(NSString *key in ids)
            for(NSDictionary *r in pool)if([r[@"id"] isEqual:key])add(r,ids==favorites?@"我的收藏":@"最近使用");
    }
    if(!hold&&(q.length||!steps.count))for(NSDictionary *r in pool){
        NSString *str=[NSString stringWithFormat:@"%@ %@ %@",r[@"title"],r[@"id"],r[@"desc"]];
        if(!q.length||[str.lowercaseString containsString:q])add(r,Reason(r));
    }
    headline.stringValue=hold?@"先讨论 · 后续步骤等你确认":steps.count?@"建议使用":q.length?@"搜索结果":hint;
    items=out;cursor=0;[self paint];
}
- (void)openAt:(NSRect)anchor rows:(NSArray *)rows favorites:(NSArray *)stars recent:(NSArray *)latest note:(NSString *)note{
    batch=[NSMutableArray new];batchHold=NO;
    finishing=NO;interacted=NO;field.stringValue=@"";plan=nil;hint=note;
    copyOnly=[note containsString:@"复制"]||[note containsString:@"不可读"]||[note containsString:@"无法读取"];
    pool=rows;favorites=stars;recent=latest;[self render];
    appear(self,position(anchor,self.frame.size));[self makeKeyWindow];[self makeFirstResponder:field];
}
- (void)showPlan:(NSDictionary *)result{
    if(!self.visible||interacted||(Hovering(self)&&![self.firstResponder isKindOfClass:NSTextView.class]))return;
    plan=result;if(![result[@"steps"] count]&&!field.stringValue.length)hint=@"没有明确匹配 · 搜索或选择技能";
    [self render];
}
- (void)controlTextDidChange:(NSNotification *)n{
    interacted=NO;plan=nil;[self render];
    if(_search)_search([(NSTextView *)field.currentEditor hasMarkedText]?@"":field.stringValue);
}
- (void)clicked:(NSButton *)sender{
    cursor=sender.tag;
    if(cursor<0||cursor>=(NSInteger)items.count)return;
    NSDictionary *row=items[cursor];
    if((NSEvent.modifierFlags&NSEventModifierFlagShift)&&[row[@"steps"] count]==1){
        NSDictionary *skill=[row[@"steps"] firstObject];
        NSUInteger n=[[batch valueForKey:@"id"] indexOfObject:skill[@"id"]];
        if(n==NSNotFound)[batch addObject:skill];else [batch removeObjectAtIndex:n];
        batchHold=batch.count&&(batchHold||[row[@"hold"] boolValue]);
        interacted=YES;[self paint];return;
    }
    [self submit];
}
- (void)submit{
    if(batch.count){
        NSArray *steps=batch.copy;BOOL hold=batchHold;
        [self finish];if(_accept)_accept(steps,hold);return;
    }
    if(cursor<0||cursor>=(NSInteger)items.count){NSBeep();return;}
    NSDictionary *item=items[cursor];[self finish];
    if(_accept)_accept(item[@"steps"],[item[@"hold"] boolValue]);
}
- (BOOL)control:(NSControl *)c textView:(NSTextView *)v doCommandBySelector:(SEL)cmd{
    if(v.hasMarkedText)return NO;
    if(cmd==@selector(cancelOperation:)){[self finish];return YES;}
    if(cmd==@selector(insertNewline:)){[self submit];return YES;}
    if(cmd!=@selector(moveDown:)&&cmd!=@selector(moveUp:))return NO;
    NSInteger n=items.count;if(n){interacted=YES;cursor=(cursor+n+(cmd==@selector(moveDown:)?1:-1))%n;[self paint];}
    return YES;
}
- (void)windowDidResignKey:(NSNotification *)n{if(!finishing)[self finish];}
- (void)finish{
    if(finishing)return;
    finishing=YES;[self orderOut:nil];field.stringValue=@"";items=nil;plan=nil;
    if(_closed)_closed();
}
@end
