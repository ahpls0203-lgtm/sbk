#include <Security/Security.h>

// 文件钥匙串的公开兼容接口。只在同进程串行区内调用，不改变钥匙串、ACL 或系统设置。
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static inline int SBKQuietBegin(void) {
    Boolean old = 0;
    if (SecKeychainGetUserInteractionAllowed(&old) != errSecSuccess) return -1;
    if (old && SecKeychainSetUserInteractionAllowed(false) != errSecSuccess) return -1;
    return old ? 1 : 0;
}
static inline bool SBKQuietEnd(int old) {
    return !old || SecKeychainSetUserInteractionAllowed(true) == errSecSuccess;
}
#pragma clang diagnostic pop
