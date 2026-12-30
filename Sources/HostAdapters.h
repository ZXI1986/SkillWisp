#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>

/// 向 Electron/Chromium 类桌面应用发出标准 AXManualAccessibility 启用请求（只读暴露控件树，不绕过任何授权）。
void HostEnableAccessibility(AXUIElementRef app);

/// 严格校验焦点元素是否属于给定白名单宿主的“主对话输入框”。
/// 排除密码框、只读控件、搜索框、聊天记录区与 IDE 代码编辑器（如 Monaco）。
/// 成功时返回 YES，并输出用于锚定浮条的容器元素与不含任何原文的结构诊断字符串。
BOOL HostMatchComposer(id element, NSDictionary *hostProfile, id *outContainer, NSString **outDiag);
