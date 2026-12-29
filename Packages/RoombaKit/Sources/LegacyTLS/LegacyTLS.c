#include "LegacyTLS.h"

#include <Security/SecureTransport.h>
#include <stdlib.h>
#include <string.h>

// SecureTransport は非推奨だが、古い本体と話すための予備として意図して使っている。
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

typedef struct {
    uint8_t *bytes;
    size_t length;
    size_t capacity;
} Buffer;

struct LegacyTLSSession {
    SSLContextRef context;
    Buffer incoming;
    Buffer outgoing;
};

/// 壊れた相手が送り続けても、ためる量はここまでにする。
static const size_t kMaximumBuffered = 4 * 1024 * 1024;

static bool BufferAppend(Buffer *buffer, const void *bytes, size_t length) {
    if (length == 0) { return true; }
    if (length > kMaximumBuffered - buffer->length) { return false; }
    size_t needed = buffer->length + length;
    if (needed > buffer->capacity) {
        size_t capacity = buffer->capacity > 0 ? buffer->capacity : 4096;
        while (capacity < needed) { capacity *= 2; }
        uint8_t *grown = realloc(buffer->bytes, capacity);
        if (grown == NULL) { return false; }
        buffer->bytes = grown;
        buffer->capacity = capacity;
    }
    memcpy(buffer->bytes + buffer->length, bytes, length);
    buffer->length = needed;
    return true;
}

static size_t BufferTake(Buffer *buffer, void *bytes, size_t capacity) {
    size_t count = buffer->length < capacity ? buffer->length : capacity;
    if (count == 0) { return 0; }
    memcpy(bytes, buffer->bytes, count);
    buffer->length -= count;
    memmove(buffer->bytes, buffer->bytes + count, buffer->length);
    return count;
}

// MARK: SecureTransport から呼ばれる、暗号文の出入り口

static OSStatus ReadCiphertext(SSLConnectionRef connection, void *data, size_t *length) {
    LegacyTLSSession *session = (LegacyTLSSession *)connection;
    size_t wanted = *length;
    *length = BufferTake(&session->incoming, data, wanted);
    return *length < wanted ? errSSLWouldBlock : errSecSuccess;
}

static OSStatus WriteCiphertext(SSLConnectionRef connection, const void *data, size_t *length) {
    LegacyTLSSession *session = (LegacyTLSSession *)connection;
    if (BufferAppend(&session->outgoing, data, *length)) { return errSecSuccess; }
    *length = 0;
    return errSecAllocate;
}

// MARK: 公開する関数

LegacyTLSSession *LegacyTLSSessionCreate(const uint16_t *suites, size_t suiteCount) {
    LegacyTLSSession *session = calloc(1, sizeof(LegacyTLSSession));
    SSLCipherSuite *enabled = calloc(suiteCount, sizeof(SSLCipherSuite));
    if (session != NULL && enabled != NULL) {
        for (size_t index = 0; index < suiteCount; index += 1) { enabled[index] = suites[index]; }
        session->context = SSLCreateContext(NULL, kSSLClientSide, kSSLStreamType);
    }
    bool isReady = session != NULL && session->context != NULL
        && SSLSetIOFuncs(session->context, ReadCiphertext, WriteCiphertext) == errSecSuccess
        && SSLSetConnection(session->context, session) == errSecSuccess
        && SSLSetProtocolVersionMin(session->context, kTLSProtocol12) == errSecSuccess
        && SSLSetProtocolVersionMax(session->context, kTLSProtocol12) == errSecSuccess
        && SSLSetEnabledCiphers(session->context, enabled, suiteCount) == errSecSuccess
        // 証明書を受け取ったところで止め、アプリ側で必ず確かめる。
        && SSLSetSessionOption(session->context, kSSLSessionOptionBreakOnServerAuth, true) == errSecSuccess;
    free(enabled);
    if (!isReady) {
        LegacyTLSSessionDestroy(session);
        return NULL;
    }
    return session;
}

void LegacyTLSSessionDestroy(LegacyTLSSession *session) {
    if (session == NULL) { return; }
    if (session->context != NULL) { CFRelease(session->context); }
    free(session->incoming.bytes);
    free(session->outgoing.bytes);
    free(session);
}

bool LegacyTLSSessionFeed(LegacyTLSSession *session, const uint8_t *bytes, size_t length) {
    return BufferAppend(&session->incoming, bytes, length);
}

size_t LegacyTLSSessionOutputLength(const LegacyTLSSession *session) {
    return session->outgoing.length;
}

size_t LegacyTLSSessionTakeOutput(LegacyTLSSession *session, uint8_t *bytes, size_t capacity) {
    return BufferTake(&session->outgoing, bytes, capacity);
}

LegacyTLSStep LegacyTLSSessionHandshake(LegacyTLSSession *session, OSStatus *status) {
    OSStatus result = SSLHandshake(session->context);
    switch (result) {
        case errSecSuccess: return LegacyTLSStepFinished;
        case errSSLWouldBlock: return LegacyTLSStepNeedsData;
        case errSSLPeerAuthCompleted: return LegacyTLSStepCheckCertificate;
        default:
            *status = result;
            return LegacyTLSStepFailed;
    }
}

SecTrustRef LegacyTLSSessionCopyTrust(LegacyTLSSession *session) {
    SecTrustRef trust = NULL;
    return SSLCopyPeerTrust(session->context, &trust) == errSecSuccess ? trust : NULL;
}

OSStatus LegacyTLSSessionWrite(LegacyTLSSession *session, const uint8_t *bytes, size_t length) {
    size_t total = 0;
    while (total < length) {
        size_t written = 0;
        OSStatus status = SSLWrite(session->context, bytes + total, length - total, &written);
        if (status != errSecSuccess) { return status; }
        if (written == 0) { return errSSLInternal; }
        total += written;
    }
    return errSecSuccess;
}

LegacyTLSRead LegacyTLSSessionRead(
    LegacyTLSSession *session, uint8_t *bytes, size_t capacity, size_t *length, OSStatus *status
) {
    *length = 0;
    OSStatus result = SSLRead(session->context, bytes, capacity, length);
    if (*length > 0) { return LegacyTLSReadAvailable; }
    switch (result) {
        case errSecSuccess:
        case errSSLWouldBlock:
            return LegacyTLSReadNeedsData;
        case errSSLClosedGraceful:
        case errSSLClosedNoNotify:
            return LegacyTLSReadClosed;
        default:
            *status = result;
            return LegacyTLSReadFailed;
    }
}

void LegacyTLSSessionClose(LegacyTLSSession *session) {
    SSLClose(session->context);
}

uint16_t LegacyTLSSessionCipherSuite(const LegacyTLSSession *session) {
    SSLCipherSuite suite = 0;
    if (SSLGetNegotiatedCipher(session->context, &suite) != errSecSuccess) { return 0; }
    return (uint16_t)suite;
}
