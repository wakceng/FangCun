#ifndef FANGCUN_SMC_BRIDGE_H
#define FANGCUN_SMC_BRIDGE_H

#include <stdint.h>

// General access is read-only. Fan writes are limited to the validated fan API
// below and require a root process. No arbitrary-key write API is exported.
// Nonzero results are IOKit errors or 0x10000 + the SMC protocol result byte.
enum {
    FC_SMC_KEY_NOT_FOUND = 0x10084,
    FC_SMC_INVALID_RESPONSE = 0x20001,
    FC_SMC_INVALID_ARGUMENT = 0x20002,
    FC_SMC_PERMISSION_REQUIRED = 0x20003,
    FC_SMC_UNSUPPORTED_FAN = 0x20004,
    FC_SMC_VERIFY_FAILED = 0x20005
};

typedef struct {
    uint32_t data_type;
    uint32_t data_size;
} FC_SMCKeyInfo;

typedef struct {
    uint8_t bytes[32];
} FC_SMCBytes;

int32_t fc_smc_open(uint32_t *connection);
void fc_smc_close(uint32_t connection);
int32_t fc_smc_key_info(uint32_t connection, const char *key, FC_SMCKeyInfo *info);
int32_t fc_smc_read(uint32_t connection, const char *key,
                    const FC_SMCKeyInfo *info, FC_SMCBytes *value);

#define FC_FAN_LIMIT 16
typedef struct {
    double minimum_rpm, maximum_rpm, actual_rpm, target_rpm;
    int32_t mode;
} FC_FanReading;
typedef struct {
    uint32_t count;
    FC_FanReading fans[FC_FAN_LIMIT];
} FC_FanSnapshot;

enum {
    FC_FAN_PHASE_NONE = 0, FC_FAN_PHASE_PREFLIGHT = 1,
    FC_FAN_PHASE_INITIAL_TARGET = 2, FC_FAN_PHASE_DIRECT_MODE = 3,
    FC_FAN_PHASE_OVERRIDE = 4, FC_FAN_PHASE_MODE_HANDOVER = 5,
    FC_FAN_PHASE_TARGET = 6, FC_FAN_PHASE_VERIFY_MODE = 7,
    FC_FAN_PHASE_VERIFY_TARGET = 8
};
typedef struct {
    int32_t phase, fan_index, status;
    int32_t has_mode, has_target, has_override;
    double mode, target_rpm, override_value, requested_rpm;
} FC_FanDiagnostic;
// Calling-thread snapshot of the original failed setting phase, captured
// before rollback. Reading this structure never performs a hardware operation.
FC_FanDiagnostic fc_smc_fans_last_diagnostic(void);

// All fans must expose supported, sane ranges/mode/target types. No writes.
int32_t fc_smc_fans_probe(uint32_t connection, FC_FanSnapshot *snapshot);
// Root-only, bounded, common-range validated and readback-verified operations.
// Any partial manual failure attempts an automatic rollback before returning.
int32_t fc_smc_fans_manual(uint32_t connection, double rpm, FC_FanSnapshot *snapshot);
int32_t fc_smc_fans_restore(uint32_t connection, FC_FanSnapshot *snapshot);

#endif
