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
static NSTextField *text(NSString *value, NSRect rect, CGFloat size, BOOL strong) {
    NSTextField *l=[NSTextField labelWithString:value];l.frame=rect;
    l.font=[NSFont systemFontOfSize:size weight:strong?NSFontWeightMedium:NSFontWeightRegular];
    l.textColor=strong?NSColor.labelColor:NSColor.secondaryLabelColor;
    l.lineBreakMode=NSLineBreakByTruncatingTail;l.maximumNumberOfLines=1;
    return l;
}
@implementation SuggestionPanel {
    NSUInteger generation;
    NSRect target;
    BOOL showing;
}
- (BOOL)canBecomeKeyWindow{return NO;}
- (BOOL)canBecomeMainWindow{return NO;}
- (instancetype)init {
    if((self=[super initWithContentRect:NSMakeRect(0,0,500,78) styleMask:NSWindowStyleMaskNonactivatingPanel|NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO])){
        self.level=NSFloatingWindowLevel;self.opaque=NO;self.backgroundColor=NSColor.clearColor;
        self.hasShadow=YES;self.hidesOnDeactivate=NO;self.releasedWhenClosed=NO;
        self.collectionBehavior=NSWindowCollectionBehaviorCanJoinAllSpaces|NSWindowCollectionBehaviorFullScreenAuxiliary|NSWindowCollectionBehaviorIgnoresCycle;
        self.animationBehavior=NSWindowAnimationBehaviorNone;
        self.sharingType=NSWindowSharingNone;
    }
    return self;
}
- (NSRect)desired:(NSRect)a size:(NSSize)size {
    CGFloat top=NSMaxY(NSScreen.screens.firstObject.frame);
    NSRect parent=NSMakeRect(a.origin.x,top-NSMaxY(a),a.size.width,a.size.height);
    NSScreen *screen=NSScreen.mainScreen;
    for(NSScreen *s in NSScreen.screens)if(NSPointInRect(NSMakePoint(NSMidX(parent),NSMidY(parent)),s.frame)){screen=s;break;}
    NSRect space=NSInsetRect(screen.visibleFrame,8,8);
    CGFloat x=MAX(NSMinX(space),MIN(NSMidX(parent)-size.width/2,NSMaxX(space)-size.width));
    CGFloat y=NSMaxY(parent)+9;
    if(y+size.height>NSMaxY(space))y=NSMinY(parent)-size.height-9;
    return NSMakeRect(round(x),round(MAX(y,NSMinY(space))),size.width,size.height);
}
- (void)follow:(NSRect)a {
    if(!showing)return;
    NSRect next=[self desired:a size:target.size];
    if(!NSEqualRects(next,target)){target=next;[self setFrame:target display:YES];}
}
- (void)pick:(NSButton *)sender {if(self.choose)self.choose(sender.tag);}
- (Tile *)button:(NSRect)frame tag:(NSInteger)tag {
    Tile *b=[[Tile alloc]initWithFrame:frame];b.bordered=NO;b.title=@"";b.wantsLayer=YES;b.layer.cornerRadius=12;
    b.target=self;b.action=@selector(pick:);b.tag=tag;b.focusRingType=NSFocusRingTypeNone;return b;
}
- (void)present:(NSArray *)rows anchor:(NSRect)a shortcuts:(BOOL)keys {
    generation++;BOOL first=!showing;showing=YES;self.ignoresMouseEvents=NO;
    BOOL narrow=a.size.width<510 && rows.count>1;
    CGFloat width=MIN(a.size.width-8,MAX(304,rows.count*190+20));
    CGFloat height=36+48*(narrow?rows.count:1);
    target=[self desired:a size:NSMakeSize(width,height)];
    NSRect rect=NSMakeRect(0,0,width,height);
    NSView *body=[[NSView alloc]initWithFrame:rect];body.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;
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
    [body addSubview:text(@"技能建议",NSMakeRect(36,height-27,80,17),12,YES)];
    NSString *hint=keys?@"Tab 选首项   Esc 收起":@"点选加入草稿";
    NSTextField *note=text(hint,NSMakeRect(101,height-26,width-140,16),11,NO);note.alignment=NSTextAlignmentRight;[body addSubview:note];
    Tile *close=[self button:NSMakeRect(width-35,height-30,24,24) tag:-1];
    close.image=[NSImage imageWithSystemSymbolName:@"xmark" accessibilityDescription:@"收起"];close.contentTintColor=NSColor.secondaryLabelColor;[body addSubview:close];
    CGFloat cell=floor((width-16)/(narrow?1:rows.count));
    for(NSInteger i=0;i<(NSInteger)rows.count;i++){
        NSDictionary *r=rows[i];NSString *key=r[@"id"];
        CGFloat x=8+(narrow?0:i*cell),y=6+(narrow?48*(rows.count-1-i):0);
        Tile *b=[self button:NSMakeRect(x,y,cell,46) tag:i];
        NSImage *sym=[NSImage imageWithSystemSymbolName:@[@"sparkle.magnifyingglass",@"square.on.square",@"wand.and.stars"][i] accessibilityDescription:nil];
        NSImageView *ic=[NSImageView imageViewWithImage:sym];ic.frame=NSMakeRect(x+10,y+13,19,19);
        ic.contentTintColor=@[NSColor.systemTealColor,NSColor.systemIndigoColor,NSColor.systemOrangeColor][i];
        [body addSubview:ic];[body addSubview:text(r[@"title"],NSMakeRect(x+36,y+22,cell-40,19),13,YES)];
        [body addSubview:text(ShortName(key),NSMakeRect(x+36,y+5,cell-40,16),11,NO)];
        [b setAccessibilityLabel:r[@"title"]];b.toolTip=key;
        [body addSubview:b positioned:NSWindowAbove relativeTo:nil];
    }
    BOOL reduce=NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    [self setFrame:first&&!reduce?NSOffsetRect(target,0,-6):target display:YES];
    if(first)self.alphaValue=0;[self orderFrontRegardless];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c){
        c.duration=reduce?.1:.26;c.timingFunction=[CAMediaTimingFunction functionWithControlPoints:.19 :.75 :.25 :1.0];
        [self.animator setAlphaValue:1];[self.animator setFrame:target display:YES];
    } completionHandler:nil];
}
- (void)dismiss:(BOOL)immediate {
    if(!showing && !immediate)return;
    showing=NO;NSUInteger token=++generation;self.ignoresMouseEvents=YES;
    if(immediate){[self orderOut:nil];self.alphaValue=0;return;}
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c){
        c.duration=.17;c.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [self.animator setAlphaValue:0];
        if(!NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion)
            [self.animator setFrame:NSOffsetRect(self->target,0,-4) display:YES];
    } completionHandler:^{if(token==self->generation)[self orderOut:nil];}];
}
@end
