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

/* Borrowed local transcript only. Exactly 1 passes the audio privacy check.
 * Null, empty, invalid UTF-8 and lengths above LX_VOICE_MAX_PAYLOAD_BYTES fail closed. */
int32_t lx_voice_audio_allowed(const uint8_t *text, uint32_t len);

/* Creation preserves the existing cloud-compatible defaults. New privacy-aware hosts must
 * successfully submit their closed privacy snapshot before exposing start to the user. */
LxVoiceHost *lx_voice_create(void);
void lx_voice_destroy(LxVoiceHost *host);
/* api_version=1, flags=0. Accepts the existing voice_input or a top-level snapshot:
 * {"kind":"voice_privacy","allow_cloud":false,"secure_input":true,"full_access":false}
 * All three flags are required JSON Booleans, decoded completely before applying. Invalid
 * requests return the existing invalid_request error without changing the privacy context.
 * A privacy acknowledgement has version=1, flags=0, status="ok", target="voice", the current
 * runtime generation and effects. Only real cancellations are returned, using the existing
 * {"type":"cancel_request","request_id":N,"generation":G} shape and original request identity;
 * privacy updates never issue provider requests. Late delivery cannot revive cancelled work;
 * explicit loosening applies only to new work. The host must also physically stop its own
 * capture, recognition and network tasks when privacy tightens.
 * Refinement provider_request effects include privacy="local_only" or "cloud_allowed" from
 * the actual runtime request. LocalOnly may only reach a lifetime-guaranteed local provider;
 * hosts must check before lifecycle/credential/transport work. Missing privacy from a legacy
 * producer means CloudAllowed only; unknown/null/non-string values must be rejected.
 * Every response payload is borrowed until the next call on this handle (or destruction);
 * copy it before calling process/deliver again. No envelope layout or signature changes. */
LxVoiceEnvelope lx_voice_process(LxVoiceHost *host, LxVoiceEnvelope request);
LxVoiceEnvelope lx_voice_deliver(LxVoiceHost *host, LxVoiceEnvelope request);

#ifdef __cplusplus
}
#endif

#endif /* LINGXI_VOICE_FFI_H */
