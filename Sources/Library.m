#import "Library.h"
#import "Match.h"
#import <QuartzCore/QuartzCore.h>

NSImage *MenuMark(void) {
    NSImage *icon=[NSImage imageWithSize:NSMakeSize(18,18) flipped:NO drawingHandler:^BOOL(NSRect r){
        [NSColor.blackColor setFill];
        for(int i=0;i<3;i++){
            CGFloat x=1.5+i*6,h=5+i*2.6;
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x,1.5,3,h) xRadius:1.5 yRadius:1.5]fill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x,h+3,3,3)]fill];
        }
        return YES;
    }];
    icon.template=YES;return icon;
}
@interface Canvas : NSView
@property(strong) NSColor *fill,*edge;
@property CGFloat radius;
@property BOOL sidebar;
@end
@implementation Canvas
- (BOOL)isFlipped{return YES;}
- (void)drawRect:(NSRect)dirty{
    NSBezierPath *shape=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds,.5,.5) xRadius:_radius yRadius:_radius];
    if(_fill){[_fill setFill];[shape fill];}
    if(_sidebar){
        NSGradient *wash=[[NSGradient alloc]initWithColors:@[
            [NSColor.systemBlueColor colorWithAlphaComponent:.04],
            [NSColor.systemIndigoColor colorWithAlphaComponent:.075],
            [NSColor.systemPurpleColor colorWithAlphaComponent:.055]]];
        [wash drawInRect:self.bounds angle:65];
    }
    if(_edge){[_edge setStroke];shape.lineWidth=1;[shape stroke];}
}
@end

static NSColor *tone(unsigned light,unsigned dark){
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *appearance){
        BOOL night=[[appearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
        unsigned rgb=night?dark:light;
        return [NSColor colorWithSRGBRed:(rgb>>16)/255.0 green:((rgb>>8)&255)/255.0 blue:(rgb&255)/255.0 alpha:1];
    }];
}
static NSColor *accent(void){return tone(0x4155D8,0xABB5FF);}
static NSColor *muted(void){return tone(0x5B6275,0xB4B9CA);}
static Canvas *box(NSView *p,NSRect frame,NSColor *color,CGFloat radius){
    Canvas *view=[[Canvas alloc]initWithFrame:frame];view.fill=color;view.radius=radius;[p addSubview:view];return view;
}
static NSTextField *caption(NSView *p,NSString *s,NSRect frame,CGFloat size,CGFloat weight,NSColor *ink){
    NSTextField *t=[NSTextField labelWithString:s?:@""];
    t.frame=frame;t.font=[NSFont systemFontOfSize:size weight:weight];t.textColor=ink?:NSColor.labelColor;
    t.maximumNumberOfLines=1;t.lineBreakMode=NSLineBreakByTruncatingTail;
    [p addSubview:t];return t;
}
static NSImage *symbol(NSString *name,CGFloat size){
    NSImage *image=[NSImage imageWithSystemSymbolName:name accessibilityDescription:nil]?:[NSImage imageWithSystemSymbolName:@"square.stack" accessibilityDescription:nil];
    return [image imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:size weight:NSFontWeightMedium]];
}
static void glyph(NSView *p,NSString *name,NSRect rect,CGFloat size,NSColor *ink){
    NSImageView *image=[NSImageView imageViewWithImage:symbol(name,size)];
    image.frame=rect;image.contentTintColor=ink;[p addSubview:image];
}
@interface Action : NSButton
@property(copy) NSString *identifierKey;
@end
@implementation Action
- (void)updateTrackingAreas{
    [super updateTrackingAreas];
    for(NSTrackingArea *tracking in self.trackingAreas)if(tracking.owner==self)[self removeTrackingArea:tracking];
    [self addTrackingArea:[[NSTrackingArea alloc]initWithRect:NSZeroRect options:NSTrackingInVisibleRect|NSTrackingMouseEnteredAndExited|NSTrackingActiveInKeyWindow owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)e{self.layer.backgroundColor=[NSColor.controlAccentColor colorWithAlphaComponent:.075].CGColor;}
- (void)mouseExited:(NSEvent *)e{self.layer.backgroundColor=NSColor.clearColor.CGColor;}
@end

static NSArray *style(NSString *identifier){
    NSDictionary *icons=@{
        @"grill-me":@[@"bubble.left.and.bubble.right.fill",@0,@"通过连续提问，帮你理清需求和限制。"],
        @"imagegen":@[@"photo.on.rectangle.angled",@1,@"根据描述生成图片、图标与插画。"],
        @"impeccable":@[@"paintpalette.fill",@2,@"检查界面布局、视觉层次与可读性。"],
        @"code-review":@[@"chevron.left.forwardslash.chevron.right",@3,@"检查代码变更，找出风险与遗漏。"],
        @"prototype":@[@"square.on.square.dashed",@4,@"制作可交互原型，验证产品想法。"],
        @"spreadsheets":@[@"tablecells.fill",@5,@"整理表格、核对数据并生成分析结果。"],
        @"presentations":@[@"rectangle.on.rectangle.angled",@4,@"将思路和资料整理为演示文稿。"],
        @"pdf":@[@"doc.richtext",@2,@"阅读、生成和检查 PDF 文件。"],
        @"diagnosing-bugs":@[@"ladybug.fill",@2,@"复现故障并定位原因。"]
    };
    return icons[ShortName(identifier).lowercaseString]?:@[@"square.stack.3d.up.fill",@0,@""];
}
static NSColor *inkFor(NSArray *style){
    return @[accent(),tone(0x0084AF,0x5BD8FA),tone(0xB94876,0xFF95B1),tone(0x7B46C8,0xC2A0FF),tone(0xAC5C18,0xFFB674),tone(0x008361,0x64DBB1)][[style[1] integerValue]];
}
@implementation SkillLibrary{
    Canvas *root,*main,*sidebar,*document;
    NSScrollView *scroll;
    NSSearchField *search;
    NSArray *pool,*filtered,*navigation,*navSymbols;
    NSMutableOrderedSet *stars,*batch;
    NSString *page,*category,*detail,*hostFilter,*lastRenderedPage;
    NSVisualEffectView *glass;
    CGFloat width,height;
}
- (instancetype)init{
    NSWindow *win=[[NSWindow alloc]initWithContentRect:NSMakeRect(0,0,1040,706)
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable|NSWindowStyleMaskResizable|NSWindowStyleMaskFullSizeContentView backing:NSBackingStoreBuffered defer:NO];
    if((self=[super initWithWindow:win])){
        win.title=@"skiiil";win.titlebarAppearsTransparent=YES;win.titleVisibility=NSWindowTitleHidden;
        win.minSize=NSMakeSize(788,596);win.releasedWhenClosed=NO;win.movableByWindowBackground=YES;
        [win center];
        root=[[Canvas alloc]initWithFrame:win.contentView.bounds];win.contentView=root;
        glass=[[NSVisualEffectView alloc]initWithFrame:NSZeroRect];glass.material=NSVisualEffectMaterialSidebar;
        glass.blendingMode=NSVisualEffectBlendingModeBehindWindow;glass.state=NSVisualEffectStateActive;
        [root addSubview:glass];
        sidebar=box(glass,NSZeroRect,nil,0);sidebar.sidebar=YES;
        main=box(root,NSZeroRect,tone(0xF8F9FC,0x1B1C21),0);
        search=[[NSSearchField alloc]initWithFrame:NSZeroRect];search.placeholderString=@"搜索技能或描述任务";
        search.font=[NSFont systemFontOfSize:14];search.controlSize=NSControlSizeLarge;
        search.delegate=self;search.sendsSearchStringImmediately=YES;
        navigation=@[@"技能库",@"我的收藏",@"工作流",@"最近使用",@"最近新增",@"使用统计",@"技能体检",@"运行诊断",@"设置"];
        navSymbols=@[@"square.grid.2x2",@"star",@"arrow.triangle.branch",@"clock",@"sparkles",@"chart.bar",@"stethoscope",@"waveform.path.ecg",@"gearshape"];
        page=@"技能库";category=@"全部";hostFilter=@"all";pool=@[];stars=[NSMutableOrderedSet new];batch=[NSMutableOrderedSet new];
        [[NSNotificationCenter defaultCenter]addObserver:self selector:@selector(resize:) name:NSWindowDidResizeNotification object:win];
    }return self;
}
- (void)resize:(NSNotification *)n{[self render];}
- (Action *)hit:(NSView *)parent at:(NSRect)rect key:(NSString *)key title:(NSString *)label action:(SEL)selector{
    Action *button=[[Action alloc]initWithFrame:rect];
    button.title=@"";button.target=self;button.action=selector;button.bordered=NO;
    button.identifierKey=key;button.wantsLayer=YES;button.layer.cornerRadius=MIN(12,rect.size.height/2);
    [button setAccessibilityLabel:label];button.toolTip=label;[parent addSubview:button];
    return button;
}
- (void)loadRows:(NSArray *)rows favorites:(NSArray *)favoriteIDs{
    NSPoint position=scroll.contentView.bounds.origin;
    pool=rows;stars=[NSMutableOrderedSet orderedSetWithArray:favoriteIDs];[self render];
    if(scroll&&position.y>0){[scroll.contentView scrollToPoint:position];[scroll reflectScrolledClipView:scroll.contentView];}
}
- (void)displayPage:(NSString *)name{
    [NSObject cancelPreviousPerformRequestsWithTarget:self];page=name;category=@"全部";detail=nil;search.stringValue=@"";[self render];
}
- (void)openSection:(Action *)sender{
    [batch removeAllObjects];
    [self displayPage:sender.identifierKey];
}
- (void)drawSidebar{
    sidebar.subviews=@[];
    sidebar.fill=[_data[@"settings"][@"glass"] isEqual:@"off"]?tone(0xF0F2F8,0x22242A):nil;
    NSImageView *brand=[NSImageView imageViewWithImage:_brandIcon?:NSApp.applicationIconImage];
    brand.frame=NSMakeRect(15,45,46,46);[sidebar addSubview:brand];
    caption(sidebar,@"skiiil",NSMakeRect(67,52,136,32),24,NSFontWeightBold,nil);
    for(NSUInteger i=0;i<navigation.count;i++){
        CGFloat y=i<5?115+40*i:i==8?height-97:355+40*(i-5);
        BOOL on=[page isEqual:navigation[i]];
        NSColor *ink=on?accent():NSColor.labelColor;
        Canvas *line=box(sidebar,NSMakeRect(12,y,190,36),on?[accent() colorWithAlphaComponent:.125]:nil,11);
        glyph(line,navSymbols[i],NSMakeRect(10,7,22,22),15,on?ink:muted());
        caption(line,navigation[i],NSMakeRect(40,8,106,21),14,on?NSFontWeightSemibold:NSFontWeightRegular,ink);
        if(i<2){
            NSString *number=[@(i==0?pool.count:stars.count) stringValue];
            caption(line,number,NSMakeRect(137,9,40,19),13,NSFontWeightMedium,on?accent():muted()).alignment=NSTextAlignmentRight;
        }
        [self hit:line at:line.bounds key:navigation[i] title:navigation[i] action:@selector(openSection:)];
    }
    caption(sidebar,@"管理",NSMakeRect(25,328,135,20),12,NSFontWeightSemibold,muted());
    box(sidebar,NSMakeRect(22,height-53,170,1),NSColor.separatorColor,0);
    BOOL live=[_watch isEqual:@"监听中"];
    box(sidebar,NSMakeRect(25,height-30,8,8),live?NSColor.systemGreenColor:NSColor.systemOrangeColor,4);
    caption(sidebar,_watch?:@"等待同步",NSMakeRect(41,height-36,145,21),12,NSFontWeightMedium,muted());
}
- (void)render{
    NSPoint savedPos=scroll&&[lastRenderedPage isEqual:page]?scroll.contentView.bounds.origin:NSZeroPoint;
    lastRenderedPage=page;
    height=root.bounds.size.height;width=root.bounds.size.width-214;
    glass.frame=NSMakeRect(0,0,214,height);sidebar.frame=glass.bounds;
    main.frame=NSMakeRect(214,0,width,height);
    [self drawSidebar];
    for(NSView *v in main.subviews)if(v!=search)[v removeFromSuperview];
    search.frame=NSMakeRect(width-333,24,252,34);
    if(!search.superview)[main addSubview:search];
    caption(main,page,NSMakeRect(30,24,184,36),25,NSFontWeightBold,nil);
    glyph(main,@"arrow.clockwise",NSMakeRect(width-66,28,28,26),16,muted());
    [self hit:main at:NSMakeRect(width-68,24,34,34) key:@"" title:@"刷新技能目录" action:@selector(refresh:)];
    BOOL list=[@[@"技能库",@"我的收藏",@"最近使用",@"最近新增"] containsObject:page];
    search.hidden=!list;
    if(detail){[self drawDetail];return;}
    if(!list){
        scroll=[[NSScrollView alloc]initWithFrame:NSMakeRect(0,68,width,height-68)];
        scroll.drawsBackground=NO;scroll.hasVerticalScroller=YES;scroll.scrollerStyle=NSScrollerStyleOverlay;
        document=[[Canvas alloc]initWithFrame:scroll.bounds];scroll.documentView=document;[main addSubview:scroll];
        [self drawPage];
        if(savedPos.y>0){[scroll.contentView scrollToPoint:savedPos];[scroll reflectScrolledClipView:scroll.contentView];}
        return;
    }
    CGFloat hx=30;
    for(NSArray *pair in @[@[@"all",@"全部宿主"],@[@"codex",@"Codex"],@[@"antigravity",@"Antigravity"],@[@"claude",@"Claude"],@[@"workbuddy",@"WorkBuddy"]]){
        NSString *hid=pair[0],*label=pair[1];
        CGFloat hw=MAX(56,label.length*10+20);
        BOOL active=[hostFilter isEqual:hid];
        Canvas *chip=box(main,NSMakeRect(hx,66,hw,24),active?[accent() colorWithAlphaComponent:.16]:nil,12);
        caption(chip,label,NSMakeRect(0,3,hw,18),12,active?NSFontWeightSemibold:NSFontWeightRegular,active?accent():muted()).alignment=NSTextAlignmentCenter;
        [self hit:chip at:chip.bounds key:hid title:label action:@selector(selectHost:)];
        hx+=hw+4;
    }
    CGFloat x=30;
    for(NSString *name in @[@"全部",@"需求与调研",@"产品与界面",@"工程交付",@"办公",@"其他"]){
        CGFloat w=name.length*13+26;
        BOOL active=[category isEqual:name];
        Canvas *chip=box(main,NSMakeRect(x,96,w,28),active?accent():nil,14);
        caption(chip,name,NSMakeRect(0,4,w,20),13,NSFontWeightMedium,active?tone(0xFFFFFF,0x1A2135):muted()).alignment=NSTextAlignmentCenter;
        [self hit:chip at:chip.bounds key:name title:name action:@selector(filter:)];
        x+=w+3;
    }
    scroll=[[NSScrollView alloc]initWithFrame:NSMakeRect(0,136,width,height-136-(batch.count?58:0))];
    scroll.drawsBackground=NO;scroll.hasVerticalScroller=YES;scroll.scrollerStyle=NSScrollerStyleOverlay;
    document=[[Canvas alloc]initWithFrame:scroll.bounds];scroll.documentView=document;[main addSubview:scroll];
    [self results];
    if(savedPos.y>0){[scroll.contentView scrollToPoint:savedPos];[scroll reflectScrolledClipView:scroll.contentView];}
    if(batch.count){
        caption(main,[NSString stringWithFormat:@"已选 %ld 项",(long)batch.count],NSMakeRect(32,height-40,180,26),14,NSFontWeightSemibold,accent());
        NSButton *b=[NSButton buttonWithTitle:@"加入草稿" target:self action:@selector(submit:)];
        b.frame=NSMakeRect(width-145,height-49,116,34);b.keyEquivalent=@"\r";[main addSubview:b];
        [self hit:main at:NSMakeRect(135,height-45,60,30) key:@"" title:@"清空" action:@selector(clearBatch:)].title=@"清空";
    }
}
- (void)selectHost:(Action *)sender{hostFilter=sender.identifierKey?:@"all";[self render];}
- (void)setActiveHostFilter:(NSString *)filter{_activeHostFilter=[filter copy];if(filter.length)hostFilter=filter;}
- (void)refresh:(id)sender{if(_reloadCatalog)_reloadCatalog();}
- (void)filter:(Action *)sender{category=sender.identifierKey;[self render];}
- (void)controlTextDidChange:(NSNotification *)n{if(detail){detail=nil;[self render];}else [self results];}
- (void)results{
    NSString *q=search.stringValue.lowercaseString;
    if([q hasPrefix:@"$"]||[q hasPrefix:@"/"])q=[q substringFromIndex:1];
    NSMutableArray *rows=[NSMutableArray array];
    for(NSDictionary *r in pool){
        NSString *k=r[@"id"];
        if(hostFilter.length&&![hostFilter isEqual:@"all"]){
            NSString *rh=r[@"host_id"]?:@"codex";
            if(![rh isEqual:hostFilter])continue;
        }
        if([page isEqual:@"我的收藏"]&&![stars containsObject:k])continue;
        if([page isEqual:@"最近使用"]&&![_recent containsObject:k])continue;
        if([page isEqual:@"最近新增"]&&![r[@"new"] boolValue])continue;
        if(![category isEqual:@"全部"]){
            if([category isEqual:@"其他"]){
                if([@[@"需求与调研",@"产品与界面",@"工程交付",@"办公"] containsObject:r[@"cat"]])continue;
            }else if(![category isEqual:r[@"cat"]])continue;
        }
        NSString *words=[NSString stringWithFormat:@"%@ %@ %@ %@ %@",k,r[@"title"],r[@"desc"]?:@"",r[@"host_id"]?:@"",style(k)[2]];
        if(q.length&&![words.lowercaseString containsString:q])continue;
        [rows addObject:r];
    }
    if([page isEqual:@"最近使用"])[rows sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){
        return [@([self->_recent indexOfObject:a[@"id"]]) compare:@([self->_recent indexOfObject:b[@"id"]])];
    }];
    filtered=rows;document.subviews=@[];
    NSInteger cols=width<645?1:2;
    CGFloat gap=16,cardWidth=floor((width-60-(cols-1)*gap)/cols);
    document.frame=NSMakeRect(0,0,width,MAX(scroll.bounds.size.height,ceil(rows.count/(double)cols)*178+12));
    if(!rows.count){
        caption(document,@"没有符合条件的技能",NSMakeRect(30,60,width-60,32),17,NSFontWeightMedium,muted()).alignment=NSTextAlignmentCenter;
    }
    for(NSUInteger i=0;i<rows.count;i++)
        [self drawCard:rows[i] frame:NSMakeRect(30+(i%cols)*(cardWidth+gap),4+(i/cols)*178,cardWidth,162)];
}
- (void)drawCard:(NSDictionary *)row frame:(NSRect)frame{
    NSString *key=row[@"id"];
    CGFloat w=frame.size.width;
    BOOL saved=[stars containsObject:key],picked=[batch containsObject:key];
    NSArray *look=style(key);NSColor *tint=inkFor(look);
    Canvas *card=box(document,frame,tone(0xFFFFFF,0x26272E),17);
    card.edge=picked?accent():tone(0xDFE3ED,0x40414A);
    Canvas *badge=box(card,NSMakeRect(18,18,42,42),[tint colorWithAlphaComponent:.105],12);
    glyph(badge,look[0],NSMakeRect(7,7,28,28),20,tint);
    caption(card,row[@"title"],NSMakeRect(72,16,w-122,24),16,NSFontWeightSemibold,nil);
    caption(card,[row[@"ambiguous"] boolValue]?key:ShortName(key),NSMakeRect(72,41,w-110,18),12,NSFontWeightRegular,muted());
    NSString *desc=[row[@"desc"] length]?row[@"desc"]:look[2];
    NSTextField *d=caption(card,desc.length?desc:Reason(row),NSMakeRect(18,74,w-36,38),13,NSFontWeightRegular,muted());
    d.maximumNumberOfLines=2;d.cell.wraps=YES;d.cell.truncatesLastVisibleLine=YES;
    NSString *hostTag=row[@"host_id"]?[NSString stringWithFormat:@"%@ · %@",row[@"cat"]?:@"其他",row[@"host_id"]]:(row[@"cat"]?:@"其他");
    caption(card,hostTag,NSMakeRect(18,125,w-125,21),12,NSFontWeightMedium,muted());
    Action *body=[self hit:card at:card.bounds key:key title:row[@"title"] action:@selector(detail:)];
    body.menu=[self menuFor:row];
    if([row[@"new"] boolValue])caption(card,@"NEW",NSMakeRect(w-89,22,42,18),10,NSFontWeightBold,accent());
    glyph(card,saved?@"star.fill":@"star",NSMakeRect(w-44,17,27,24),16,saved?NSColor.systemOrangeColor:muted());
    [self hit:card at:NSMakeRect(w-48,12,36,35) key:key title:saved?@"取消收藏":@"收藏" action:@selector(star:)];
    Canvas *use=box(card,NSMakeRect(w-96,114,78,32),[accent() colorWithAlphaComponent:.095],16);
    BOOL enabled=!row[@"usable"]||[row[@"usable"] boolValue];
    caption(use,!enabled?@"待确认":picked?@"✓  已选":@"＋ 使用",NSMakeRect(0,6,78,21),13,NSFontWeightSemibold,accent()).alignment=NSTextAlignmentCenter;
    [self hit:use at:use.bounds key:key title:@"使用此技能" action:@selector(use:)].enabled=enabled;
}
- (NSDictionary *)row:(NSString *)key{
    for(NSDictionary *r in pool)if([key isEqual:r[@"id"]])return r;
    return nil;
}
- (void)detail:(Action *)sender{
    if((NSEvent.modifierFlags&NSEventModifierFlagShift)||NSApp.currentEvent.clickCount==2){[self use:sender];return;}
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [self performSelector:@selector(showDetail:) withObject:[self row:sender.identifierKey] afterDelay:.22];
}
- (void)showDetail:(NSDictionary *)row{
    detail=row[@"id"];[self render];
}
- (void)drawDetail{
    NSDictionary *r=[self row:detail];
    Action *back=[self hit:main at:NSMakeRect(24,83,98,32) key:page title:@"返回" action:@selector(openSection:)];
    back.title=@"‹  返回列表";back.contentTintColor=accent();
    if(!r)return;
    NSArray *look=style(detail);NSColor *tint=inkFor(look);
    Canvas *surface=box(main,NSMakeRect(30,135,width-60,328),tone(0xFFFFFF,0x26272E),20);
    surface.edge=NSColor.separatorColor;
    Canvas *badge=box(surface,NSMakeRect(25,28,58,58),[tint colorWithAlphaComponent:.10],17);
    glyph(badge,look[0],NSMakeRect(10,10,38,38),27,tint);
    caption(surface,r[@"title"],NSMakeRect(100,30,width-210,34),21,NSFontWeightSemibold,nil);
    caption(surface,[@"$" stringByAppendingString:ShortName(detail)],NSMakeRect(100,61,width-210,21),14,NSFontWeightRegular,muted());
    NSTextField *d=caption(surface,[r[@"desc"] length]?r[@"desc"]:look[2],NSMakeRect(25,114,width-110,72),15,NSFontWeightRegular,muted());
    d.cell.wraps=YES;d.maximumNumberOfLines=3;
    caption(surface,[NSString stringWithFormat:@"宿主    %@       ·       来源    %@       ·       %@",r[@"host_id"]?:@"codex",r[@"source"]?:@"本机",r[@"status"]?:@"待确认"],NSMakeRect(25,201,width-130,27),13,NSFontWeightRegular,muted());
    Canvas *use=box(surface,NSMakeRect(25,253,132,42),accent(),21);
    caption(use,@"＋ 加入草稿",NSMakeRect(0,10,132,23),15,NSFontWeightSemibold,tone(0xFFFFFF,0x171B28)).alignment=NSTextAlignmentCenter;
    [self hit:use at:use.bounds key:detail title:@"加入草稿" action:@selector(use:)].enabled=!r[@"usable"]||[r[@"usable"] boolValue];
    [self hit:surface at:NSMakeRect(173,254,110,39) key:detail title:@"收藏" action:@selector(star:)].title=[stars containsObject:detail]?@"取消收藏":@"☆ 收藏";
}
- (void)star:(Action *)sender{
    NSString *key=sender.identifierKey;BOOL add=![stars containsObject:key];
    if(add)[stars addObject:key];else [stars removeObject:key];
    if(_favorite)_favorite(key,add);[self render];
}
- (void)use:(Action *)sender{
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    NSString *key=sender.identifierKey;
    if([self row:key][@"usable"]&&![[self row:key][@"usable"] boolValue])return;
    if(NSEvent.modifierFlags&NSEventModifierFlagShift){
        if([batch containsObject:key])[batch removeObject:key];else [batch addObject:key];
        [self render];return;
    }
    NSDictionary *r=[self row:key];if(_useSkills&&r)_useSkills(@[r]);
}
- (void)clearBatch:(id)sender{[batch removeAllObjects];[self render];}
- (void)submit:(id)sender{
    NSMutableArray *rows=[NSMutableArray new];
    for(NSString *k in batch){NSDictionary *r=[self row:k];if(!r){NSBeep();return;}[rows addObject:r];}
    if(rows.count&&_useSkills){[batch removeAllObjects];[self render];_useSkills(rows);}
}
- (void)focusSearch{[self displayPage:@"技能库"];[self.window makeFirstResponder:search];}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)cmd{
    if(view.hasMarkedText||cmd!=@selector(insertNewline:))return NO;
    if(batch.count)[self submit:nil];
    else if(filtered.count&&_useSkills&&[filtered[0][@"usable"] boolValue])_useSkills(@[filtered[0]]);
    return YES;
}
- (void)configure:(NSPopUpButton *)sender{
    NSArray *choice=sender.selectedItem.representedObject;
    if(_command&&choice.count==2)_command(choice[0],choice[1]);
}
- (void)listAction:(Action *)sender{
    if(_command)_command(sender.identifierKey,@"");
}
- (void)useFlow:(Action *)sender{
    NSArray *ids=_data[@"flows"][sender.tag][1];
    NSMutableArray *steps=[NSMutableArray new];
    for(NSString *key in ids){
        NSDictionary *r=[self row:key];
        if(!r||![r[@"usable"] boolValue]){NSBeep();return;}
        [steps addObject:r];
    }
    if(_useSkills&&steps.count)_useSkills(steps);
}
- (void)preferences:(NSMenuItem *)sender{
    NSArray *pair=sender.representedObject;
    if([pair[0] isEqual:@"copy"]){
        NSDictionary *r=[self row:pair[1]];
        if(!r)return;
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setString:Instruction(@[r],NO) forType:NSPasteboardTypeString];
    }else if(_command)_command(pair[0],pair[1]);
}
- (NSMenu *)menuFor:(NSDictionary *)row{
    NSMenu *m=[NSMenu new];
    for(NSArray *pair in @[@[@"复制提示词",@"copy"],@[@"优先推荐",@"prefer"],@[@"静音",@"mute"],@[@"恢复默认",@"reset"]]){
        NSMenuItem *item=[m addItemWithTitle:pair[0] action:@selector(preferences:) keyEquivalent:@""];
        item.target=self;item.representedObject=@[pair[1],row[@"id"]];
        if([_data[@"prefs"][@"rules"][row[@"id"]] isEqual:pair[1]])item.state=NSControlStateValueOn;
    }
    return m;
}
- (void)drawPage{
    NSMutableArray *lines=[NSMutableArray new];
    NSDictionary *h=_data[@"health"],*settings=_data[@"settings"];
    NSArray *toggle=@[@"off",@"关闭",@"on",@"开启"];
    if([page isEqual:@"设置"]){
        [lines addObjectsFromArray:@[
            @[@"通用"],@[@"登录时启动",@"login",toggle],@[@"界面语言",@"简体中文"],@[@"菜单栏",@"常驻"],
            @[@"智能推荐"],@[@"自动推荐",@"auto",toggle],
            @[@"灵敏度",@"sensitivity",@[@"balanced",@"平衡",@"quiet",@"安静",@"active",@"积极"]],
            @[@"输入停顿",@"delay",@[@"600",@"0.6 秒",@"400",@"0.4 秒",@"900",@"0.9 秒",@"1200",@"1.2 秒"]],
            @[@"浮条默认显示",@"limit",@[@"3",@"3 项",@"2",@"2 项",@"1",@"1 项"]],
            @[@"本机模型"],@[@"识别模式",@"mode",@[@"smart",@"智能",@"light",@"轻量",@"deep",@"深度"]],
            @[@"智能模式 · 本机 7B 复核",@"local7B",@[@"ask",@"首次提醒",@"deny",@"关闭",@"allow",@"允许"]],
            @[@"技能同步"],@[@"自动监听技能目录",@"watch",toggle],@[@"新增技能系统通知",@"notify",toggle],
            @[@"目录状态",_watch?:@"正在初始化"],@[@"立即刷新",@"!refresh"],
            @[@"输入与快捷键"],@[@"快速搜索",@"shortcut",@[@"option",@"⌥ Space",@"shift",@"⇧ ⌥ Space",@"control",@"⌃ ⌥ Space",@"off",@"关闭"]],
            @[@"Tab 采纳首项",@"tab",toggle],@[@"使用后保持管理窗口打开",@"keepOpen",toggle],
            @[@"插入位置",@"草稿开头 · 由你发送"],
            @[@"外观"],@[@"主题",@"theme",@[@"system",@"跟随系统",@"light",@"浅色",@"dark",@"深色"]],
            @[@"侧栏材质",@"glass",@[@"on",@"系统毛玻璃",@"off",@"不透明"]],
            @[@"减弱动态效果",@"reduce",toggle],
            @[@"隐私与权限"],@[@"辅助功能",_connection?:@"未连接"],@[@"打开辅助功能设置",@"!permission"],
            @[@"为当前输入框选择项目",@"!project"],@[@"清除步骤和项目上下文",@"!clear"],
            @[@"清除最近使用记录",@"!recent"],@[@"清除诊断记录",@"!logs"],
            @[@"关于"],@[@"skiiil · 智能技能助手",NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"]?:@"0.4.0"],
            @[@"更新说明",@"!changes"],@[@"访问 GitHub",@"!github"]]];
    }else if([page isEqual:@"工作流"]){
        [lines addObject:@[@"按顺序加入草稿，后续步骤等你确认"]];
        for(NSArray *flow in _data[@"flows"]){
            NSMutableArray *names=[NSMutableArray new];BOOL ok=YES;
            for(NSString *k in flow[1]){
                NSDictionary *r=[self row:k];[names addObject:r[@"title"]?:ShortName(k)];
                if(![r[@"usable"] boolValue])ok=NO;
            }
            [lines addObject:@[flow[0],[names componentsJoinedByString:@" → "],@[],@([_data[@"flows"] indexOfObjectIdenticalTo:flow]),@(ok)]];
        }
    }else if([page isEqual:@"运行诊断"]){
        [lines addObject:@[@"仅显示本次运行状态，不记录草稿和选区原文"]];
        [lines addObjectsFromArray:_diagnostics?:@[]];
        [lines addObject:@[@"重新检测",@"!refresh"]];
    }else if([page isEqual:@"使用统计"]){
        [lines addObject:@[@"近 30 天 · 仅统计已记录的事件"]];
        for(NSString *key in [[h[@"counts"] allKeys] sortedArrayUsingSelector:@selector(compare:)]){
            NSDictionary *n=h[@"counts"][key];
            [lines addObject:@[[self row:key][@"title"]?:ShortName(key),[NSString stringWithFormat:@"推荐 %@    采纳 %@    调用 %@",n[@"suggest"]?:@0,n[@"accept"]?:@0,n[@"used"]?:@0]]];
        }
    }else if([page isEqual:@"技能体检"]){
        [lines addObject:@[@"目录检查"]];
        [lines addObject:@[@"仍在观察或待确认",[h[@"observing"] stringValue]?:@"—"]];
        for(NSString *key in h[@"lost"])[lines addObject:@[ShortName(key),@"已移除或停用"]];
        for(NSArray *names in h[@"duplicates"])[lines addObject:@[[names componentsJoinedByString:@" · "],@"同名，需选择来源"]];
        for(NSString *key in h[@"idle"])[lines addObject:@[ShortName(key),@"30 天未见调用"]];
    }else if([page isEqual:@"更新说明"]){
        [lines addObjectsFromArray:@[@[@"0.4.0"],@[@"原生窗口",@"技能库、工作流、设置与诊断"],@[@"输入",@"选区推荐、批量插入、技能去重"],@[@"目录",@"实时监听、增量索引"],@[@"返回设置",@"!settings"]]];
    }
    if(lines.count<2)[lines addObject:@[@"暂无记录",@""]];
    CGFloat y=6;
    for(NSArray *line in lines){
        BOOL flow=line.count==5;
        if(line.count==1){
            caption(document,line[0],NSMakeRect(37,y+13,width-75,23),13,NSFontWeightSemibold,muted());y+=42;continue;
        }
        CGFloat w=width-60;
        Canvas *row=box(document,NSMakeRect(30,y,w,flow?88:49),tone(0xFFFFFF,0x26272E),10);
        caption(row,line[0],NSMakeRect(15,14,flow?w-124:w*.54,23),14,NSFontWeightMedium,nil).toolTip=line[0];
        if(flow){
            caption(row,line[1],NSMakeRect(15,45,w-124,33),12,NSFontWeightRegular,muted()).toolTip=line[1];
            Action *btn=[self hit:row at:NSMakeRect(w-109,24,97,36) key:@"" title:@"使用工作流" action:@selector(useFlow:)];
            btn.tag=[line[3] integerValue];btn.enabled=[line[4] boolValue];btn.title=btn.enabled?@"＋ 使用":@"需要修复";btn.contentTintColor=accent();
        }else if(line.count==3){
            NSPopUpButton *b=[[NSPopUpButton alloc]initWithFrame:NSMakeRect(w-196,8,180,32) pullsDown:NO];
            NSArray *options=line[2];
            for(int j=0;j+1<options.count;j+=2){
                [b addItemWithTitle:options[j+1]];b.lastItem.representedObject=@[line[1],options[j]];
                if([settings[line[1]] isEqual:options[j]])[b selectItem:b.lastItem];
            }
            b.target=self;b.action=@selector(configure:);[row addSubview:b];
        }else if([line[1] hasPrefix:@"!"]){
            Action *btn=[self hit:row at:row.bounds key:[line[1] substringFromIndex:1] title:line[0] action:@selector(listAction:)];
            glyph(row,@"chevron.right",NSMakeRect(w-40,13,24,22),13,muted());btn.bordered=NO;
        }else{
            NSTextField *value=caption(row,line[1],NSMakeRect(w*.48,15,w*.52-17,22),13,NSFontWeightRegular,muted());
            value.alignment=NSTextAlignmentRight;value.toolTip=line[1];
        }
        y+=flow?98:52;
    }
    document.frame=NSMakeRect(0,0,width,MAX(scroll.bounds.size.height,y+22));
}

@end
