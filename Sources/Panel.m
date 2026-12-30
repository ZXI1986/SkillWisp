#import "Panel.h"
#import "Match.h"
#import <QuartzCore/QuartzCore.h>

@interface Tile : NSButton
@end
@implementation Tile
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)acceptsFirstResponder { return NO; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for(NSTrackingArea *a in self.trackingAreas)if(a.owner==self)[self removeTrackingArea:a];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingActiveAlways|NSTrackingMouseEnteredAndExited|NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)event {self.layer.backgroundColor=[NSColor.controlAccentColor colorWithAlphaComponent:0.13].CGColor;}
- (void)mouseExited:(NSEvent *)event {self.layer.backgroundColor=NSColor.clearColor.CGColor;}
@end
@interface DragBody : NSView
@property(copy) void (^onResetPosition)(void);
@property(copy) void (^onDragStart)(void);
@property(copy) void (^onDragEnd)(BOOL moved);
@end
@implementation DragBody
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (NSView *)hitTest:(NSPoint)point {
    NSView *hit = [super hitTest:point];
    if (!hit) return nil;
    // 仅放行可交互按钮（Tile），标题文本、图标与背景全部交由 DragBody 统一拖拽
    for (NSView *cur = hit; cur && cur != self; cur = cur.superview) {
        if ([cur isKindOfClass:Tile.class]) return hit;
    }
    return self;
}
- (void)mouseDown:(NSEvent *)event {
    if (event.clickCount == 2 && _onResetPosition) {
        _onResetPosition();
        return;
    }
    NSWindow *win = self.window;
    if (!win) return;
    NSPoint startMouse = NSEvent.mouseLocation;
    NSPoint startOrigin = win.frame.origin;
    __block BOOL moved = NO;
    if (_onDragStart) _onDragStart();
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
        if (moved || hypot(dx, dy) >= 2.0) {
            moved = YES;
            [win setFrameOrigin:NSMakePoint(round(startOrigin.x + dx), round(startOrigin.y + dy))];
        }
    }];
    if (_onDragEnd) _onDragEnd(moved);
}
- (void)rightMouseDown:(NSEvent *)event {
    NSMenu *m = [NSMenu new];
    NSMenuItem *item = [m addItemWithTitle:@"恢复默认位置" action:@selector(resetPos:) keyEquivalent:@""];
    item.target = self;
    [NSMenu popUpContextMenu:m withEvent:event forView:self];
}
- (void)resetPos:(id)sender { if (_onResetPosition) _onResetPosition(); }
@end

static NSTextField *text(NSString *value, NSRect rect, CGFloat size, BOOL strong) {
    NSTextField *l=[NSTextField labelWithString:value];l.frame=rect;
    l.font=[NSFont systemFontOfSize:size weight:strong?NSFontWeightMedium:NSFontWeightRegular];
    l.textColor=strong?NSColor.labelColor:NSColor.secondaryLabelColor;
    l.lineBreakMode=NSLineBreakByTruncatingTail;l.maximumNumberOfLines=1;
    return l;
}
@implementation SuggestionPanel {
    NSUInteger generation;
    NSRect target, lastParent, lastAnchor;
    BOOL showing, dragging;
}
- (BOOL)canBecomeKeyWindow{return NO;}
- (BOOL)canBecomeMainWindow{return NO;}
- (instancetype)init {
    if((self=[super initWithContentRect:NSMakeRect(0,0,500,78) styleMask:NSWindowStyleMaskNonactivatingPanel|NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO])){
        self.level=NSFloatingWindowLevel;self.opaque=NO;self.backgroundColor=NSColor.clearColor;
        self.hasShadow=YES;self.hidesOnDeactivate=NO;self.releasedWhenClosed=NO;
        self.movableByWindowBackground=NO;
        self.collectionBehavior=NSWindowCollectionBehaviorCanJoinAllSpaces|NSWindowCollectionBehaviorFullScreenAuxiliary|NSWindowCollectionBehaviorIgnoresCycle;
        self.animationBehavior=NSWindowAnimationBehaviorNone;
        self.sharingType=NSWindowSharingNone;
    }
    return self;
}
- (NSRect)parentScreenRect:(NSRect)a {
    CGFloat top=NSMaxY(NSScreen.screens.firstObject.frame);
    return NSMakeRect(a.origin.x,top-NSMaxY(a),a.size.width,a.size.height);
}
- (NSRect)baseDesired:(NSRect)a size:(NSSize)size {
    NSRect parent=[self parentScreenRect:a];
    lastParent=parent;
    NSScreen *screen=NSScreen.mainScreen;
    for(NSScreen *s in NSScreen.screens)if(NSPointInRect(NSMakePoint(NSMidX(parent),NSMidY(parent)),s.frame)){screen=s;break;}
    NSRect space=NSInsetRect(screen.visibleFrame,8,8);
    CGFloat x=MAX(NSMinX(space),MIN(NSMidX(parent)-size.width/2,NSMaxX(space)-size.width));
    CGFloat y=NSMaxY(parent)+9;
    if(y+size.height>NSMaxY(space))y=NSMinY(parent)-size.height-9;
    return NSMakeRect(round(x),round(MAX(y,NSMinY(space))),size.width,size.height);
}
- (NSString *)hostScopeKey {
    if([_source hasPrefix:@"Antigravity"])return @"agy";
    if([_source hasPrefix:@"Claude"])return @"claude";
    if([_source hasPrefix:@"WorkBuddy"])return @"wb";
    if([_source hasPrefix:@"Codex"])return @"codex";
    return @"global";
}
- (NSRect)desired:(NSRect)a size:(NSSize)size {
    NSRect base=[self baseDesired:a size:size];
    NSUserDefaults *ud=NSUserDefaults.standardUserDefaults;
    NSString *hk=[self hostScopeKey];
    NSString *flagKey=[@"PanelCustom_" stringByAppendingString:hk];
    BOOL hasHost=[ud boolForKey:flagKey];
    if(!hasHost&&![ud boolForKey:@"PanelCustom_global"])return base;
    NSString *scope=hasHost?hk:@"global";
    // 按浮条中心与输入框中心/顶边的相对偏移定位，各智能体可独立记忆拖放位置
    CGFloat centerDX=[ud doubleForKey:[@"PanelCenterDX_" stringByAppendingString:scope]];
    CGFloat bottomDY=[ud doubleForKey:[@"PanelBottomDY_" stringByAppendingString:scope]];
    CGFloat desiredX=NSMidX(lastParent)+centerDX-size.width*0.5;
    CGFloat desiredY=NSMaxY(lastParent)+bottomDY;
    NSScreen *screen=NSScreen.mainScreen;
    for(NSScreen *s in NSScreen.screens)if(NSPointInRect(NSMakePoint(desiredX+size.width/2,desiredY+size.height/2),s.frame)){screen=s;break;}
    NSRect space=NSInsetRect(screen.visibleFrame,8,8);
    CGFloat x=MAX(NSMinX(space),MIN(desiredX,NSMaxX(space)-size.width));
    CGFloat y=MAX(NSMinY(space),MIN(desiredY,NSMaxY(space)-size.height));
    return NSMakeRect(round(x),round(y),size.width,size.height);
}
- (void)saveDraggedOffset {
    if(NSIsEmptyRect(lastParent))return;
    CGFloat centerDX=NSMidX(self.frame)-NSMidX(lastParent);
    CGFloat bottomDY=NSMinY(self.frame)-NSMaxY(lastParent);
    NSUserDefaults *ud=NSUserDefaults.standardUserDefaults;
    for(NSString *scope in @[[self hostScopeKey],@"global"]){
        [ud setBool:YES forKey:[@"PanelCustom_" stringByAppendingString:scope]];
        [ud setDouble:centerDX forKey:[@"PanelCenterDX_" stringByAppendingString:scope]];
        [ud setDouble:bottomDY forKey:[@"PanelBottomDY_" stringByAppendingString:scope]];
    }
    [ud synchronize];
    target=self.frame;
}
- (void)resetCustomOffset {
    NSUserDefaults *ud=NSUserDefaults.standardUserDefaults;
    for(NSString *scope in @[[self hostScopeKey],@"global",@"codex",@"agy",@"claude",@"wb"]){
        [ud removeObjectForKey:[@"PanelCustom_" stringByAppendingString:scope]];
        [ud removeObjectForKey:[@"PanelCenterDX_" stringByAppendingString:scope]];
        [ud removeObjectForKey:[@"PanelBottomDY_" stringByAppendingString:scope]];
    }
    [ud removeObjectForKey:@"PanelHasCustomOffset"];
    [ud removeObjectForKey:@"PanelOffsetX"];
    [ud removeObjectForKey:@"PanelOffsetY"];
    [ud synchronize];
    if(showing&&!NSIsEmptyRect(lastAnchor)){
        target=[self desired:lastAnchor size:target.size];
        [self setFrame:target display:YES animate:YES];
    }
}
- (void)follow:(NSRect)a {
    if(!showing||dragging)return;
    lastAnchor=a;
    NSRect next=[self desired:a size:target.size];
    if(!NSEqualRects(next,target)){target=next;[self setFrame:target display:YES];}
}
- (void)pick:(NSButton *)sender {if(self.choose)self.choose(sender.tag);}
- (Tile *)button:(NSRect)frame tag:(NSInteger)tag {
    Tile *b=[[Tile alloc]initWithFrame:frame];b.bordered=NO;b.title=@"";b.wantsLayer=YES;b.layer.cornerRadius=12;
    b.target=self;b.action=@selector(pick:);b.tag=tag;b.focusRingType=NSFocusRingTypeNone;return b;
}
- (void)present:(NSArray *)rows anchor:(NSRect)a shortcuts:(BOOL)keys {
    generation++;BOOL first=!showing;showing=YES;self.ignoresMouseEvents=NO;lastAnchor=a;
    BOOL flow=rows.count>1;
    BOOL narrow=flow&&(_expanded||a.size.width<510);
    NSUInteger visible=MIN(rows.count,_expanded?6:(_limit?:3));
    CGFloat width=MIN(a.size.width-8,narrow?394:MAX(324,visible*190+20));
    CGFloat height=36+48*(narrow?visible:1)+(flow?36:0);
    target=[self desired:a size:NSMakeSize(width,height)];
    NSRect rect=NSMakeRect(0,0,width,height);
    DragBody *body=[[DragBody alloc]initWithFrame:rect];
    body.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;
    __weak SuggestionPanel *weakSelf=self;
    body.onDragStart=^{SuggestionPanel *s=weakSelf;if(s)s->dragging=YES;};
    body.onDragEnd=^(BOOL moved){SuggestionPanel *s=weakSelf;if(s){s->dragging=NO;if(moved)[s saveDraggedOffset];}};
    body.onResetPosition=^{[weakSelf resetCustomOffset];};
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
    if(@available(macOS 26,*)){
        NSGlassEffectView *glass=[[NSGlassEffectView alloc]initWithFrame:rect];
        glass.style=NSGlassEffectViewStyleRegular;glass.cornerRadius=21;glass.contentView=body;
        self.contentView=glass;
    }else
#endif
    {
        NSVisualEffectView *blur=[[NSVisualEffectView alloc]initWithFrame:rect];
        blur.material=NSVisualEffectMaterialPopover;blur.blendingMode=NSVisualEffectBlendingModeBehindWindow;
        blur.state=NSVisualEffectStateActive;blur.wantsLayer=YES;blur.layer.cornerRadius=19;blur.layer.masksToBounds=YES;
        [blur addSubview:body];self.contentView=blur;
    }
    NSImageView *mark=[NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"sparkles" accessibilityDescription:nil]];
    mark.frame=NSMakeRect(16,height-26,15,15);mark.contentTintColor=NSColor.systemTealColor;[body addSubview:mark];
    NSString *title=flow?[NSString stringWithFormat:@"%@ · %lu 步",rows.count>2?@"建议工作流":@"建议组合",(unsigned long)rows.count]:@"技能建议";
    [body addSubview:text(title,NSMakeRect(36,height-27,120,17),12,YES)];
    NSString *hint=_discussion?@"先讨论":keys?@"Tab 首项  Esc 收起":(_source?:@"点选加入草稿");
    NSTextField *note=text(hint,NSMakeRect(144,height-26,width-184,16),11,NO);
    note.alignment=NSTextAlignmentRight;[body addSubview:note];
    if(flow){
        Tile *more=[self button:NSMakeRect(11,6,84,27) tag:-3];
        more.title=_expanded?@"收起步骤 ↑":@"查看步骤 ↓";more.font=[NSFont systemFontOfSize:12];
        [body addSubview:more];
        Tile *apply=[self button:NSMakeRect(width-126,6,113,27) tag:-2];
        apply.title=_batch.count?[NSString stringWithFormat:@"加入 %ld 项",(long)_batch.count]:_discussion?@"加入讨论计划":@"采纳完整流程";
        apply.font=[NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        apply.contentTintColor=NSColor.controlAccentColor;
        apply.layer.backgroundColor=[NSColor.controlAccentColor colorWithAlphaComponent:.10].CGColor;
        [body addSubview:apply];
        if(width>350)[body addSubview:text(_discussion?@"后续等待确认":@"按住 ⇧ 多选",NSMakeRect(104,11,width-233,16),11,NO)];
    }
    Tile *close=[self button:NSMakeRect(width-35,height-30,24,24) tag:-1];
    close.image=[NSImage imageWithSystemSymbolName:@"xmark" accessibilityDescription:@"收起"];close.contentTintColor=NSColor.secondaryLabelColor;[body addSubview:close];
    CGFloat cell=floor((width-16)/(narrow?1:visible));
    for(NSInteger i=0;i<(NSInteger)visible;i++){
        NSDictionary *r=rows[i];NSString *key=r[@"id"];
        CGFloat x=8+(narrow?0:i*cell),y=6+(flow?36:0)+(narrow?48*(visible-1-i):0);
        Tile *b=[self button:NSMakeRect(x,y,cell,46) tag:i];
        NSImage *sym=[NSImage imageWithSystemSymbolName:@[@"sparkle.magnifyingglass",@"square.on.square",@"wand.and.stars"][i%3] accessibilityDescription:nil];
        NSImageView *ic=[NSImageView imageViewWithImage:sym];ic.frame=NSMakeRect(x+10,y+13,19,19);
        ic.contentTintColor=@[NSColor.systemTealColor,NSColor.systemIndigoColor,NSColor.systemOrangeColor][i%3];
        if(flow){
            NSTextField *num=text([_batch containsObject:key]?@"✓":[NSString stringWithFormat:@"%02ld",(long)i+1],NSMakeRect(x+7,y+13,27,19),12,YES);
            num.textColor=i==0?NSColor.controlAccentColor:NSColor.secondaryLabelColor;
            [body addSubview:num];
        }else [body addSubview:ic];
        [body addSubview:text(r[@"title"],NSMakeRect(x+36,y+22,cell-40,19),13,YES)];
        NSString *sigil=([_source containsString:@"Antigravity"]||[_source containsString:@"Claude"]||[_source containsString:@"WorkBuddy"])?@"/":@"$";
        [body addSubview:text(_expanded?Reason(r):[sigil stringByAppendingString:ShortName(key)],NSMakeRect(x+36,y+5,cell-40,16),11,NO)];
        [b setAccessibilityLabel:r[@"title"]];b.toolTip=Reason(r);
        if(_discussion&&i>0){b.enabled=NO;b.toolTip=@"当前只讨论需求，确认后再开始后续步骤";}
        [body addSubview:b positioned:NSWindowAbove relativeTo:nil];
    }
    BOOL reduce=NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion||[NSUserDefaults.standardUserDefaults boolForKey:@"ReduceMotion"];
    [self setFrame:first&&!reduce?NSOffsetRect(target,0,-10):target display:YES];
    if(first)self.alphaValue=0;
    [self orderFrontRegardless];
    if(first&&!reduce){
        body.wantsLayer=YES;
        CGFloat cx=width*0.5,cy=height*0.5;
        CATransform3D startT=CATransform3DIdentity;
        startT=CATransform3DTranslate(startT,cx,cy,0);
        startT=CATransform3DScale(startT,0.972,0.972,1.0);
        startT=CATransform3DTranslate(startT,-cx,-cy,0);
        CASpringAnimation *spring=[CASpringAnimation animationWithKeyPath:@"transform"];
        spring.fromValue=[NSValue valueWithCATransform3D:startT];
        spring.toValue=[NSValue valueWithCATransform3D:CATransform3DIdentity];
        spring.mass=1.0;
        spring.stiffness=175.0;
        spring.damping=24.0;
        spring.initialVelocity=0.0;
        spring.duration=spring.settlingDuration;
        body.layer.transform=CATransform3DIdentity;
        [body.layer addAnimation:spring forKey:@"dampedAppear"];
    }
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c){
        c.duration=reduce?.12:(first?.44:.34);
        // 过阻尼长尾减速曲线：柔和起步 + 细腻空气阻尼刹停
        c.timingFunction=[CAMediaTimingFunction functionWithControlPoints:.16 :1.0 :.22 :1.0];
        [self.animator setAlphaValue:1];
        [self.animator setFrame:target display:YES];
    } completionHandler:nil];
}
- (void)dismiss:(BOOL)immediate {
    if(!showing && !immediate)return;
    showing=NO;NSUInteger token=++generation;self.ignoresMouseEvents=YES;
    if(immediate){[self orderOut:nil];self.alphaValue=0;return;}
    BOOL reduce=NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion||[NSUserDefaults.standardUserDefaults boolForKey:@"ReduceMotion"];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c){
        c.duration=reduce?.10:.25;
        c.timingFunction=[CAMediaTimingFunction functionWithControlPoints:.25 :.1 :.25 :1.0];
        [self.animator setAlphaValue:0];
        if(!reduce)[self.animator setFrame:NSOffsetRect(self->target,0,-6) display:YES];
    } completionHandler:^{if(token==self->generation)[self orderOut:nil];}];
}
@end
