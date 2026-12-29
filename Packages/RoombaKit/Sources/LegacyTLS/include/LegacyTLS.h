#ifndef LEGACY_TLS_H
#define LEGACY_TLS_H

#include <CoreFoundation/CoreFoundation.h>
#include <Security/SecTrust.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

CF_ASSUME_NONNULL_BEGIN

/// iOS標準の旧TLS機能（SecureTransport）を、通信から切り離して使うための薄い層。
///
/// Network.framework は AES-CBC-SHA256 の暗号方式を送らない（2026年12月に実測）ため、
/// それしか受け付けない本体のための予備として用意しています。
///
/// 通信は呼び出し側が行います。届いた暗号文を Feed で渡し、送るべき暗号文を
/// TakeOutput で取り出してください。1つのセッションは同じキューからだけ使えます。
typedef struct LegacyTLSSession LegacyTLSSession;

typedef CF_CLOSED_ENUM(int32_t, LegacyTLSStep) {
    /// 相手からの続きを待っている。
    LegacyTLSStepNeedsData = 0,
    /// 相手の証明書を受け取った。確かめて問題がなければ、もう一度 Handshake を呼ぶ。
    LegacyTLSStepCheckCertificate = 1,
    /// 暗号化通信が成立した。
    LegacyTLSStepFinished = 2,
    /// 成立しなかった。
    LegacyTLSStepFailed = 3
};

typedef CF_CLOSED_ENUM(int32_t, LegacyTLSRead) {
    LegacyTLSReadAvailable = 0,
    LegacyTLSReadNeedsData = 1,
    /// 相手が正常に閉じた。
    LegacyTLSReadClosed = 2,
    LegacyTLSReadFailed = 3
};

/// TLS 1.2 のクライアントを作る。`suites` は優先順の暗号方式。作れなければ NULL。
LegacyTLSSession *_Nullable LegacyTLSSessionCreate(const uint16_t *suites, size_t suiteCount);
void LegacyTLSSessionDestroy(LegacyTLSSession *session);

/// 相手から届いた暗号文を渡す。メモリが足りなければ false。
bool LegacyTLSSessionFeed(LegacyTLSSession *session, const uint8_t *bytes, size_t length);

/// 相手へ送るべき暗号文の長さと、その取り出し。
size_t LegacyTLSSessionOutputLength(const LegacyTLSSession *session);
size_t LegacyTLSSessionTakeOutput(LegacyTLSSession *session, uint8_t *bytes, size_t capacity);

/// 挨拶を進める。失敗したときだけ `status` に理由が入る。
LegacyTLSStep LegacyTLSSessionHandshake(LegacyTLSSession *session, OSStatus *status);

/// 相手の証明書。まだ届いていなければ NULL。
SecTrustRef _Nullable LegacyTLSSessionCopyTrust(LegacyTLSSession *session) CF_RETURNS_RETAINED;

/// 平文を暗号化して、送るべき暗号文に加える。
OSStatus LegacyTLSSessionWrite(LegacyTLSSession *session, const uint8_t *bytes, size_t length);

/// 届いた暗号文を平文にして取り出す。
LegacyTLSRead LegacyTLSSessionRead(
    LegacyTLSSession *session, uint8_t *bytes, size_t capacity, size_t *length, OSStatus *status
);

/// 閉じる合図を、送るべき暗号文に加える。
void LegacyTLSSessionClose(LegacyTLSSession *session);

/// 成立した暗号方式の番号。
uint16_t LegacyTLSSessionCipherSuite(const LegacyTLSSession *session);

CF_ASSUME_NONNULL_END

#endif
