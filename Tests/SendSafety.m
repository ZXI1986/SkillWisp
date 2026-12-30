// Exercise the shipping insertion code with a fake AX tree. No events leave this process.
#import "../Sources/Insertion.h"
static NSString *draft;
static BOOL sibling, marked, lost, allowPress, panel, closed, stable;
static NSString *typed;
static int keys, wrong, presses, returns, accepted;
static CFRange selection;
static AXError readMock(AXUIElementRef e, CFStringRef k, CFTypeRef *out) {
    NSString *obj=(__bridge NSString *)e;
    id v=nil;
    CGPoint pt={100,400}; CGSize size={500,80};
    CFRange ime={0,1};
    if(CFEqual(k,kAXPositionAttribute)) v=CFBridgingRelease(AXValueCreate(kAXValueCGPointType,&pt));
    if(CFEqual(k,kAXSizeAttribute)) v=CFBridgingRelease(AXValueCreate(kAXValueCGSizeType,&size));
    if(CFEqual(k,kAXSelectedTextRangeAttribute)) v=CFBridgingRelease(AXValueCreate(kAXValueCFRangeType,&selection));
    if(marked&&CFEqual(k,CFSTR("AXMarkedTextRange"))) v=CFBridgingRelease(AXValueCreate(kAXValueCFRangeType,&ime));
    if(CFEqual(k,kAXWindowAttribute)) v=@"win";
    if(CFEqual(k,kAXEnabledAttribute)) v=@YES;
    if(CFEqual(k,kAXRoleAttribute)) v= [obj isEqual:@"hit"]?(sibling?@"AXButton":@"AXMenuItem"):@"AXMenu";
    if(CFEqual(k,kAXParentAttribute)&&[obj isEqual:@"hit"]) v=@"parent";
    if(CFEqual(k,kAXChildrenAttribute)&&[obj isEqual:@"parent"]) v=@[@"label"];
    if(CFEqual(k,kAXValueAttribute)) v=[obj isEqual:@"field"]?draft:([obj isEqual:@"hit"]?(sibling?@"Send":@"demo"):([obj isEqual:@"label"]?@"demo":nil));
    *out=CFBridgingRetain(v);
    return v?kAXErrorSuccess:kAXErrorNoValue;
}
static void capture(CGEventRef event) {
    if(CGEventGetType(event)!=kCGEventKeyDown)return;
    int code=(int)CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode);
    if(code==36||code==76){ returns++; if(closed)wrong++; }
    if(marked||(lost&&keys))wrong++;
    UniChar units[20];UniCharCount n=0;
    CGEventKeyboardGetUnicodeString(event,20,&n,units);
    typed=[NSString stringWithCharacters:units length:n];
    keys++;
}
static AXError pressMock(void){
    presses++;
    if(sibling||closed||lost||marked)wrong++;
    else {accepted++;draft=@"\uFFFC";}
    return kAXErrorSuccess;
}
static AXError hitMock(AXUIElementRef *hit){
    if(!panel)return kAXErrorNoValue;
    *hit=(AXUIElementRef)CFBridgingRetain(@"hit");
    // The popup can disappear immediately after AX returns its last snapshot.
    if(!stable)closed=YES;
    return kAXErrorSuccess;
}
#define AXUIElementCopyAttributeValue readMock
#define AXUIElementGetPid(e,p) (*(p)=42,kAXErrorSuccess)
#define AXUIElementSetAttributeValue(e,k,v) (AXValueGetValue((AXValueRef)(v),kAXValueCFRangeType,&selection)?kAXErrorSuccess:kAXErrorFailure)
#define AXUIElementCreateApplication(p) ((AXUIElementRef)CFBridgingRetain(@"app"))
#define AXUIElementSetMessagingTimeout(a,t) ((void)0)
#define AXUIElementCopyElementAtPosition(a,x,y,h) ((void)(x),hitMock(h))
#define AXUIElementCopyActionNames(e,out) (*(out)=(CFArrayRef)CFBridgingRetain(allowPress?@[@"AXPress"]:@[]),kAXErrorSuccess)
#define AXUIElementPerformAction(e,a) pressMock()
#define CGEventPostToPid(pid,event) capture(event)
#define usleep(t) ((void)0)
#import "../Sources/Insertion.m"
int main(void){ @autoreleasepool {
    AXUIElementRef f=(__bridge AXUIElementRef)@"field";
    panel=YES;
    for(NSString *sigil in @[@"$",@"/"]){
        draft=[sigil stringByAppendingString:@"demo"];selection=CFRangeMake(5,0);
        stable=NO;closed=NO;allowPress=NO;sibling=NO;
        confirmCompletionChip(f,42,sigil,@"demo",^BOOL{return YES;});
        closed=NO;stable=YES;allowPress=YES;sibling=YES;
        confirmCompletionChip(f,42,sigil,@"demo",^BOOL{return YES;});
        sibling=NO;
        confirmCompletionChip(f,42,sigil,@"demo",^BOOL{return YES;});
    }
    printf("Return=%d unrelated presses=%d valid picks=%d\n",returns,presses-accepted,accepted);
    panel=NO;
    for(int i=0;i<2;i++){
        draft=@"";marked=i==0;lost=i==1;keys=0;
        NSDictionary *plan=@{@"insert":@"$demo",@"replace":@"",@"native_trigger_mode":@YES,@"trigger_sigil":@"$",@"trigger_skill":@"demo"};
        ApplyInsertionChunks(@"field",42,plan,^BOOL{return !(lost&&keys);},^BOOL{return YES;},NULL,NULL);
        printf("%s keys=%d\n",marked?"IME":"focus lost after first key",keys);
    }
    // A completion list can take focus immediately after the first input event.
    if(![typed isEqual:@"$demo"] || keys!=1){puts("partial command on focus change");return 3;}
    // A long token may require multiple chunks. Do not deliver the second
    // chunk if focus moved after the first one.
    keys=0;lost=YES;marked=NO;
    NSDictionary *multi=@{@"insert":@"/abcdefghijklmnopqrst ",@"replace":@"",
        @"native_trigger_mode":@YES,@"trigger_sigil":@"/",@"trigger_skill":@"abcdefghijklmnopqrst",
        @"chunks":@[@"/abcdefghijklmno",@"pqrst "]};
    if(ApplyInsertionChunks(@"field",42,multi,^BOOL{return !keys;},^BOOL{return YES;},NULL,NULL)
       ||keys!=1||![typed isEqual:@"/abcdefghijklmno"])return 4;
    marked=NO;lost=NO;panel=YES;allowPress=YES;stable=YES;
    // Closed popup, wrong caret, same-window focus shift, and IME must all be inert.
    draft=@"$demo";int successful=accepted;
    for(int i=0;i<1000;i++){
        @autoreleasepool{
            selection=CFRangeMake(i%4==0?4:5,0);
            marked=i%4==1;
            panel=i%4!=2;
            confirmCompletionChip(f,42,@"$",@"demo",^BOOL{return i%4!=3;});
        }
    }
    printf("1000 invalid states: extra actions=%d\n",accepted-successful);
    if(wrong||returns||accepted!=2||keys!=1)return 1;
    for (NSNumber *key in @[@36,@76,@48]){
        if(postKey(42,key.unsignedShortValue,0,nil))return 2;
    }
    return keys!=1;
}}
