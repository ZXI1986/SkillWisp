#import "HostAdapters.h"

static id axVal(id element, CFStringRef attr) {
    if (!element) return nil;
    CFTypeRef ref = NULL;
    if (AXUIElementCopyAttributeValue((__bridge AXUIElementRef)element, attr, &ref) != kAXErrorSuccess) return nil;
    return CFBridgingRelease(ref);
}

static NSRect axBounds(id element) {
    id pos = axVal(element, kAXPositionAttribute);
    id sz = axVal(element, kAXSizeAttribute);
    CGPoint pt = {0};
    CGSize size = {0};
    if (!pos || !sz ||
        !AXValueGetValue((__bridge AXValueRef)pos, kAXValueCGPointType, &pt) ||
        !AXValueGetValue((__bridge AXValueRef)sz, kAXValueCGSizeType, &size)) {
        return NSZeroRect;
    }
    return (NSRect){pt, size};
}

static BOOL containsClass(NSArray *classes, NSArray<NSString *> *targets) {
    if (![classes isKindOfClass:NSArray.class]) return NO;
    for (id c in classes) {
        if (![c isKindOfClass:NSString.class]) continue;
        NSString *lower = [c lowercaseString];
        for (NSString *t in targets) {
            if ([lower containsString:t.lowercaseString]) return YES;
        }
    }
    return NO;
}

static BOOL isCodeEditorOrSearch(id element, NSRect rect) {
    NSString *subrole = axVal(element, kAXSubroleAttribute);
    if ([subrole isEqual:@"AXSecureTextField"] || [subrole isEqual:@"AXSearchField"]) return YES;

    NSArray *classes = axVal(element, CFSTR("AXDOMClassList"));
    if (containsClass(classes, @[@"monaco", @"inputarea", @"view-lines", @"cm-content", @"ace_text-input", @"search"])) {
        return YES;
    }
    NSString *domId = [axVal(element, CFSTR("AXDOMIdentifier")) lowercaseString] ?: @"";
    if ([domId containsString:@"search"] || [domId containsString:@"filter"] || [domId containsString:@"find"]) {
        return YES;
    }
    NSString *hint = [NSString stringWithFormat:@"%@ %@",
        axVal(element, kAXDescriptionAttribute) ?: @"",
        axVal(element, kAXPlaceholderValueAttribute) ?: @""].lowercaseString;
    if ((rect.size.height > 0 && rect.size.height < 42) &&
        ([hint containsString:@"search"] || [hint containsString:@"搜索"] || [hint containsString:@"查找"] || [hint containsString:@"filter"])) {
        return YES;
    }
    // 排除高度占据大面积的代码编辑器正文区域（主对话输入框通常高度 < 420px）
    if (rect.size.height > 460) return YES;

    // 向上检查 3 层祖先，排除位于代码编辑器或搜索面板内部的子输入框
    id anc = axVal(element, kAXParentAttribute);
    for (int i = 0; i < 3 && anc; i++, anc = axVal(anc, kAXParentAttribute)) {
        NSArray *ancClasses = axVal(anc, CFSTR("AXDOMClassList"));
        if (containsClass(ancClasses, @[@"monaco-editor", @"editor-container", @"find-widget", @"quick-input"])) {
            return YES;
        }
    }
    return NO;
}

static NSInteger countButtonsIn(id container) {
    NSInteger buttons = 0;
    NSArray *children = axVal(container, kAXChildrenAttribute);
    if (![children isKindOfClass:NSArray.class]) return 0;
    for (id child in children) {
        NSString *role = axVal(child, kAXRoleAttribute);
        if ([@[@"AXButton", @"AXPopUpButton"] containsObject:role]) {
            buttons++;
        } else if ([role isEqual:@"AXGroup"] || [role isEqual:@"AXToolbar"]) {
            NSArray *sub = axVal(child, kAXChildrenAttribute);
            if ([sub isKindOfClass:NSArray.class] && sub.count <= 12) {
                for (id leaf in sub) {
                    NSString *lr = axVal(leaf, kAXRoleAttribute);
                    if ([@[@"AXButton", @"AXPopUpButton"] containsObject:lr]) buttons++;
                }
            }
        }
    }
    return buttons;
}

void HostEnableAccessibility(AXUIElementRef app) {
    if (!app) return;
    AXUIElementSetAttributeValue(app, CFSTR("AXManualAccessibility"), kCFBooleanTrue);
    AXUIElementSetAttributeValue(app, CFSTR("AXEnhancedUserInterface"), kCFBooleanTrue);
}

BOOL HostMatchComposer(id element, NSDictionary *hostProfile, id *outContainer, NSString **outDiag) {
    if (!element || ![hostProfile isKindOfClass:NSDictionary.class]) return NO;

    NSString *hostId = hostProfile[@"id"] ?: @"unknown";
    NSString *hostName = hostProfile[@"display_name"] ?: hostId;
    NSDictionary *fp = hostProfile[@"composer"];
    NSString *role = axVal(element, kAXRoleAttribute);
    NSString *subrole = axVal(element, kAXSubroleAttribute);
    NSRect editRect = axBounds(element);

    // 严禁密码框或只读控件
    if ([subrole isEqual:@"AXSecureTextField"]) {
        if (outDiag) *outDiag = [NSString stringWithFormat:@"%@ · 跳过密码框", hostName];
        return NO;
    }
    id editable = axVal(element, CFSTR("AXEditable"));
    if ([editable isKindOfClass:NSNumber.class] && ![editable boolValue]) {
        if (outDiag) *outDiag = [NSString stringWithFormat:@"%@ · 非编辑区 (%@)", hostName, role ?: @"nil"];
        return NO;
    }

    // 仅允许文本输入控件（AXTextArea，或具备 AXNumberOfCharacters / AXSelectedTextRange 且可编辑的富文本区）
    BOOL roleOk = [role isEqual:@"AXTextArea"];
    if (!roleOk && [@[@"AXGroup", @"AXWebArea", @"AXTextField"] containsObject:role]) {
        BOOL hasTextCap = axVal(element, kAXNumberOfCharactersAttribute) != nil ||
                          axVal(element, kAXSelectedTextRangeAttribute) != nil;
        roleOk = hasTextCap && (![editable isKindOfClass:NSNumber.class] || [editable boolValue]);
    }
    if (!roleOk) {
        if (outDiag) *outDiag = [NSString stringWithFormat:@"%@ · 焦点非输入框 (role=%@)", hostName, role ?: @"nil"];
        return NO;
    }

    CGFloat minWidth = [fp[@"min_width"] doubleValue] ?: 200.0;
    if (editRect.size.width < minWidth || editRect.size.height < 14) {
        if (outDiag) *outDiag = [NSString stringWithFormat:@"%@ · 尺寸不符 (%.0f×%.0f)", hostName, editRect.size.width, editRect.size.height];
        return NO;
    }
    if (isCodeEditorOrSearch(element, editRect)) {
        if (outDiag) *outDiag = [NSString stringWithFormat:@"%@ · 排除代码区/搜索框 (%@ %.0f×%.0f)", hostName, role, editRect.size.width, editRect.size.height];
        return NO;
    }

    NSArray *classes = axVal(element, CFSTR("AXDOMClassList"));
    NSInteger minButtons = [fp[@"min_sibling_buttons"] integerValue];

    // Codex 保持 0.4.0 既有严格校验（ProseMirror + 父容器 >=2 按钮）
    if ([hostId isEqual:@"codex"]) {
        if (![classes containsObject:@"ProseMirror"]) {
            if (outDiag) *outDiag = [NSString stringWithFormat:@"%@ · 非 ProseMirror (%@)", hostName, role];
            return NO;
        }
        id par = axVal(element, kAXParentAttribute);
        NSRect pr = axBounds(par);
        NSInteger btns = countButtonsIn(par);
        if (pr.size.width < 264 || pr.size.height <= editRect.size.height || btns < MAX(2, minButtons)) {
            if (outDiag) *outDiag = [NSString stringWithFormat:@"%@ · 容器按钮不足 (btns=%ld)", hostName, (long)btns];
            return NO;
        }
        if (outContainer) *outContainer = par;
        if (outDiag) {
            *outDiag = [NSString stringWithFormat:@"%@ · %@ (%.0f×%.0f) btns=%ld",
                        hostName, role, editRect.size.width, editRect.size.height, (long)btns];
        }
        return YES;
    }

    // Antigravity / Claude / WorkBuddy / Custom：
    // 沿父链向上最多 8 层寻找包含发送/操作按钮且包裹输入框的对话输入区容器，排除孤立普通文本框
    id cur = axVal(element, kAXParentAttribute);
    id matchedContainer = nil;
    NSInteger matchedButtons = 0;
    for (int depth = 0; depth < 8 && cur; depth++, cur = axVal(cur, kAXParentAttribute)) {
        NSRect cr = axBounds(cur);
        if (cr.size.width < editRect.size.width || cr.size.height < editRect.size.height) continue;
        // 排除整窗根容器（过大会把窗口标题栏按钮误算进来）
        if (cr.size.height > 520) break;
        NSInteger btns = countButtonsIn(cur);
        if (btns >= MAX(1, minButtons)) {
            matchedContainer = cur;
            matchedButtons = btns;
            break;
        }
    }

    // 若命中明确的 composer DOM 类名（如 ProseMirror / lexical / tiptap / chat-input），即使按钮在更深层也允许挂钩
    NSArray *expectedClasses = fp[@"mac_dom_classes"];
    BOOL classHint = containsClass(classes, [expectedClasses isKindOfClass:NSArray.class] ? expectedClasses : @[]);
    if (!matchedContainer && !classHint) {
        if (outDiag) {
            NSString *cls = [classes isKindOfClass:NSArray.class] ? [classes componentsJoinedByString:@","] : @"";
            if (cls.length > 48) cls = [cls substringToIndex:48];
            *outDiag = [NSString stringWithFormat:@"%@ · 未找到对话按钮容器 (%@ %.0f×%.0f cls=%@)",
                        hostName, role, editRect.size.width, editRect.size.height, cls];
        }
        return NO;
    }

    id anchor = matchedContainer ?: axVal(element, kAXParentAttribute) ?: element;
    if (outContainer) *outContainer = anchor;
    if (outDiag) {
        *outDiag = [NSString stringWithFormat:@"%@ · %@ (%.0f×%.0f) btns=%ld%@",
                    hostName, role, editRect.size.width, editRect.size.height,
                    (long)matchedButtons, classHint ? @" · DOM命中" : @""];
    }
    return YES;
}
