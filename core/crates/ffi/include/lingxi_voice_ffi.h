#ifndef LINGXI_VOICE_FFI_H
#define LINGXI_VOICE_FFI_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct LxVoiceHost LxVoiceHost;

typedef struct LxVoiceEnvelope {
    uint32_t api_version;
    uint32_t flags;
    const uint8_t *payload;
    uint32_t payload_len;
} LxVoiceEnvelope;

enum {
    LX_VOICE_API_VERSION = 1,
    LX_VOICE_MAX_PAYLOAD_BYTES = 1048576,
    LX_VOICE_MAX_RESPONSE_BYTES = 1048576,
};

LxVoiceHost *lx_voice_create(void);
void lx_voice_destroy(LxVoiceHost *host);
LxVoiceEnvelope lx_voice_process(LxVoiceHost *host, LxVoiceEnvelope request);
LxVoiceEnvelope lx_voice_deliver(LxVoiceHost *host, LxVoiceEnvelope request);

#ifdef __cplusplus
}
#endif

#endif /* LINGXI_VOICE_FFI_H */
