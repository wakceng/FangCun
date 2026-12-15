#ifndef FANGCUN_FAN_SESSION_BRIDGE_H
#define FANGCUN_FAN_SESSION_BRIDGE_H
#include <stdint.h>
#include <stddef.h>
typedef struct FC_FanSession FC_FanSession;
enum { FC_FAN_STARTUP_STAGE_BASE = 0x30000 };
// Local-debug transport: explicit OS Authorization Services prompt, no daemon
// registration or permanent install. The helper must match the CDHash sealed
// into the calling app's Info.plist and its enclosing bundle must validate.
int32_t fc_fan_session_open(const char *helper_path, const char *expected_cdhash,
                            const char *app_bundle_path, FC_FanSession **session);
// Detail for a structured helper startup error returned on this calling thread.
int32_t fc_fan_session_startup_error_detail(void);
// Fixed verbs only: probe, set(integer RPM), auto, heartbeat, cancel-timer. No arbitrary key,
// executable, file, environment, or shell command reaches the privileged side.
int32_t fc_fan_session_request(FC_FanSession *session, const char *verb, int32_t rpm,
                               char *reply, size_t reply_size);
// A timed positive RPM target, restored to automatic after 1...86400 seconds.
int32_t fc_fan_session_request_timed(FC_FanSession *session, int32_t rpm, uint32_t seconds,
                                     char *reply, size_t reply_size);
void fc_fan_session_close(FC_FanSession *session);
#endif
