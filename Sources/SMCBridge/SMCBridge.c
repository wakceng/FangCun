#include "SMCBridge.h"
#include <IOKit/IOKitLib.h>
#include <mach/mach.h>
#include <stddef.h>
#include <string.h>

// AppleSMC's user-client packet ABI, not a public Apple API. Keep all protocol
// commands private to this file so callers cannot request a write operation.
typedef struct {
    uint8_t major, minor, build, reserved;
    uint16_t release;
} FC_SMCVersion;

typedef struct {
    uint16_t version, length;
    uint32_t cpu, gpu, memory;
} FC_SMCLimits;

typedef struct {
    uint32_t size, type;
    uint8_t attributes;
} FC_SMCInfoPacket;

typedef struct {
    uint32_t key;
    FC_SMCVersion version;
    FC_SMCLimits limits;
    FC_SMCInfoPacket info;
    uint8_t result, status, command;
    uint32_t index;
    uint8_t bytes[32];
} FC_SMCPacket;

_Static_assert(sizeof(FC_SMCPacket) == 80, "Unexpected AppleSMC packet ABI");
_Static_assert(offsetof(FC_SMCPacket, bytes) == 48, "Unexpected AppleSMC payload offset");

static int encode_key(const char *key, uint32_t *result) {
    if (!key || strlen(key) != 4) return 0;
    *result = ((uint32_t)(uint8_t)key[0] << 24) |
              ((uint32_t)(uint8_t)key[1] << 16) |
              ((uint32_t)(uint8_t)key[2] << 8) | (uint8_t)key[3];
    return 1;
}

static int32_t transact(uint32_t connection, const FC_SMCPacket *request,
                        FC_SMCPacket *response) {
    memset(response, 0, sizeof(*response));
    size_t response_size = sizeof(*response);
    kern_return_t result = IOConnectCallStructMethod(connection, 2, request,
        sizeof(*request), response, &response_size);
    if (result != KERN_SUCCESS) return result;
    if (response_size != sizeof(*response)) return FC_SMC_INVALID_RESPONSE;
    if (response->result != 0) return 0x10000 + response->result;
    return 0;
}

int32_t fc_smc_open(uint32_t *connection) {
    if (!connection) return FC_SMC_INVALID_ARGUMENT;
    *connection = IO_OBJECT_NULL;
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault,
        IOServiceMatching("AppleSMC"));
    if (!service) return kIOReturnNotFound;
    kern_return_t result = IOServiceOpen(service, mach_task_self(), 0, connection);
    IOObjectRelease(service);
    return result;
}

void fc_smc_close(uint32_t connection) {
    if (connection != IO_OBJECT_NULL) IOServiceClose(connection);
}

int32_t fc_smc_key_info(uint32_t connection, const char *key, FC_SMCKeyInfo *info) {
    FC_SMCPacket request = {0}, response = {0};
    if (!info || !encode_key(key, &request.key)) return FC_SMC_INVALID_ARGUMENT;
    memset(info, 0, sizeof(*info));
    request.command = 9;
    int32_t result = transact(connection, &request, &response);
    if (result != 0) return result;
    if (response.info.size == 0 || response.info.size > 32)
        return FC_SMC_INVALID_RESPONSE;
    info->data_type = response.info.type;
    info->data_size = response.info.size;
    return 0;
}

int32_t fc_smc_read(uint32_t connection, const char *key,
                    const FC_SMCKeyInfo *info, FC_SMCBytes *value) {
    FC_SMCPacket request = {0}, response = {0};
    if (!info || !value || !encode_key(key, &request.key) ||
        info->data_size == 0 || info->data_size > sizeof(value->bytes))
        return FC_SMC_INVALID_ARGUMENT;
    memset(value, 0, sizeof(*value));
    request.command = 5;
    request.info.size = info->data_size;
    int32_t result = transact(connection, &request, &response);
    if (result == 0) memcpy(value->bytes, response.bytes, info->data_size);
    return result;
}

// Fan-control protocol facts are independently implemented from AppleSMC's
// packet layout and observed key semantics. Only this file can issue command 6.
#include <math.h>
#include <stdio.h>
#include <unistd.h>
#include <time.h>

#define FC_FOURCC(a,b,c,d) ((uint32_t)(a)<<24 | (uint32_t)(b)<<16 | (uint32_t)(c)<<8 | (uint32_t)(d))

static unsigned last_validated_fan_count;

typedef struct {
    char mode_key[5], target_key[5];
    FC_SMCKeyInfo mode_info, target_info;
} FC_FanKeys;

static void fan_key(char key[5], unsigned index, const char *suffix) {
    snprintf(key, 5, "F%X%s", index, suffix);
}

static int32_t read_scalar(uint32_t connection, const char *key, double *value,
                           FC_SMCKeyInfo *metadata) {
    FC_SMCKeyInfo info;
    FC_SMCBytes bytes;
    int32_t status = fc_smc_key_info(connection, key, &info);
    if (status) return status;
    status = fc_smc_read(connection, key, &info, &bytes);
    if (status) return status;
    if (info.data_type == FC_FOURCC('f','l','t',' ') && info.data_size == 4) {
        float scalar;
        memcpy(&scalar, bytes.bytes, 4);
        *value = scalar;
    } else if (info.data_type == FC_FOURCC('f','p','e','2') && info.data_size == 2) {
        *value = ((unsigned)bytes.bytes[0] * 256 + bytes.bytes[1]) / 4.0;
    } else if (info.data_type == FC_FOURCC('u','i','8',' ') && info.data_size == 1) {
        *value = bytes.bytes[0];
    } else if (info.data_type == FC_FOURCC('u','i','1','6') && info.data_size == 2) {
        *value = (unsigned)bytes.bytes[0] * 256 + bytes.bytes[1];
    } else return FC_SMC_UNSUPPORTED_FAN;
    if (!isfinite(*value)) return FC_SMC_INVALID_RESPONSE;
    if (metadata) *metadata = info;
    return 0;
}

static int32_t fan_keys(uint32_t connection, unsigned index, FC_FanKeys *keys) {
    fan_key(keys->mode_key, index, "md");
    int32_t status = fc_smc_key_info(connection, keys->mode_key, &keys->mode_info);
    if (status == FC_SMC_KEY_NOT_FOUND) {
        fan_key(keys->mode_key, index, "Md");
        status = fc_smc_key_info(connection, keys->mode_key, &keys->mode_info);
    }
    if (status) return status;
    if (keys->mode_info.data_type != FC_FOURCC('u','i','8',' ') || keys->mode_info.data_size != 1)
        return FC_SMC_UNSUPPORTED_FAN;
    fan_key(keys->target_key, index, "Tg");
    status = fc_smc_key_info(connection, keys->target_key, &keys->target_info);
    if (status) return status;
    if (!((keys->target_info.data_type == FC_FOURCC('f','l','t',' ') && keys->target_info.data_size == 4) ||
          (keys->target_info.data_type == FC_FOURCC('f','p','e','2') && keys->target_info.data_size == 2)))
        return FC_SMC_UNSUPPORTED_FAN;
    return 0;
}

int32_t fc_smc_fans_probe(uint32_t connection, FC_FanSnapshot *snapshot) {
    if (!snapshot) return FC_SMC_INVALID_ARGUMENT;
    memset(snapshot, 0, sizeof(*snapshot));
    double count;
    int32_t status = read_scalar(connection, "FNum", &count, NULL);
    if (status) return status;
    if (count < 1 || count > FC_FAN_LIMIT || floor(count) != count) return FC_SMC_UNSUPPORTED_FAN;
    for (unsigned index = 0; index < (unsigned)count; index++) {
        FC_FanKeys keys;
        status = fan_keys(connection, index, &keys);
        if (status) return status;
        FC_FanReading *fan = &snapshot->fans[index];
        char key[5];
        fan_key(key, index, "Mn");
        if ((status = read_scalar(connection, key, &fan->minimum_rpm, NULL))) return status;
        fan_key(key, index, "Mx");
        if ((status = read_scalar(connection, key, &fan->maximum_rpm, NULL))) return status;
        fan_key(key, index, "Ac");
        if ((status = read_scalar(connection, key, &fan->actual_rpm, NULL))) return status;
        double mode;
        if ((status = read_scalar(connection, keys.mode_key, &mode, NULL))) return status;
        if ((status = read_scalar(connection, keys.target_key, &fan->target_rpm, NULL))) return status;
        if (fan->minimum_rpm < 0 || fan->maximum_rpm <= 0 || fan->minimum_rpm > fan->maximum_rpm ||
            fan->maximum_rpm > 40000 || fan->actual_rpm < 0 || fan->actual_rpm > 40000 ||
            fan->target_rpm < 0 || fan->target_rpm > 40000 || (mode != 0 && mode != 1 && mode != 3))
            return FC_SMC_INVALID_RESPONSE;
        fan->mode = (int32_t)mode;
    }
    snapshot->count = (uint32_t)count;
    last_validated_fan_count = (unsigned)count;
    return 0;
}

static int32_t write_known(uint32_t connection, const char *key, const FC_SMCKeyInfo *info,
                           const uint8_t *bytes) {
    if (geteuid() != 0) return FC_SMC_PERMISSION_REQUIRED;
    FC_SMCPacket request = {0}, response = {0};
    if (!encode_key(key, &request.key) || !info || info->data_size < 1 || info->data_size > 32)
        return FC_SMC_INVALID_ARGUMENT;
    request.command = 6;
    request.info.size = info->data_size;
    request.info.type = info->data_type; // preserve queried value type as well as size
    memcpy(request.bytes, bytes, info->data_size);
    int32_t status = transact(connection, &request, &response);
    return status;
}

static int32_t write_byte(uint32_t connection, const char *key, uint8_t value) {
    FC_SMCKeyInfo info;
    int32_t status = fc_smc_key_info(connection, key, &info);
    if (status) return status;
    if (info.data_type != FC_FOURCC('u','i','8',' ') || info.data_size != 1)
        return FC_SMC_UNSUPPORTED_FAN;
    return write_known(connection, key, &info, &value);
}

static int32_t write_target(uint32_t connection, const FC_FanKeys *keys, double rpm) {
    uint8_t bytes[32] = {0};
    if (keys->target_info.data_type == FC_FOURCC('f','l','t',' ')) {
        float target = (float)rpm;
        memcpy(bytes, &target, 4);
    } else {
        if (rpm > 16383.75) return FC_SMC_INVALID_ARGUMENT;
        unsigned target = (unsigned)lround(rpm * 4);
        bytes[0] = (uint8_t)(target >> 8);
        bytes[1] = (uint8_t)target;
    }
    return write_known(connection, keys->target_key, &keys->target_info, bytes);
}

static int32_t verify_automatic(uint32_t connection, FC_FanSnapshot *snapshot) {
    int32_t status = fc_smc_fans_probe(connection, snapshot);
    if (status) return status;
    for (unsigned i = 0; i < snapshot->count; i++) {
        if (snapshot->fans[i].mode != 0 && snapshot->fans[i].mode != 3) return FC_SMC_VERIFY_FAILED;
    }
    double forced;
    status = read_scalar(connection, "Ftst", &forced, NULL);
    if (status == 0 && forced != 0) return FC_SMC_VERIFY_FAILED;
    if (status != 0 && status != FC_SMC_KEY_NOT_FOUND) return status;
    return 0;
}

int32_t fc_smc_fans_restore(uint32_t connection, FC_FanSnapshot *snapshot) {
    if (geteuid() != 0) return FC_SMC_PERMISSION_REQUIRED;
    if (!snapshot) return FC_SMC_INVALID_ARGUMENT;
    // Restore does not depend on Ac/Mn/Mx/Tg being readable. Use a fresh bounded
    // fan count, or the previously validated count held by this process. The
    // independent watchdog validated the same count before acknowledging ARM.
    double count_value;
    unsigned count = last_validated_fan_count;
    if (read_scalar(connection, "FNum", &count_value, NULL) == 0 &&
        count_value >= 1 && count_value <= FC_FAN_LIMIT && floor(count_value) == count_value)
        count = (unsigned)count_value;
    int32_t first = count ? 0 : FC_SMC_UNSUPPORTED_FAN;
    int32_t global = write_byte(connection, "Ftst", 0);
    if (global != 0 && global != FC_SMC_KEY_NOT_FOUND) first = global;
    for (unsigned i = 0; i < count; i++) {
        char mode_key[5];
        FC_SMCKeyInfo mode_info;
        fan_key(mode_key, i, "md");
        int32_t status = fc_smc_key_info(connection, mode_key, &mode_info);
        if (status == FC_SMC_KEY_NOT_FOUND) {
            fan_key(mode_key, i, "Md");
            status = fc_smc_key_info(connection, mode_key, &mode_info);
        }
        if (!status) status = write_byte(connection, mode_key, 0);
        if (status && !first) first = status;
        FC_FanKeys keys;
        double mode, forced;
        int32_t mode_status = read_scalar(connection, mode_key, &mode, NULL);
        int32_t forced_status = read_scalar(connection, "Ftst", &forced, NULL);
        int auto_confirmed = mode_status == 0 && (mode == 0 || mode == 3) &&
            ((forced_status == 0 && forced == 0) || forced_status == FC_SMC_KEY_NOT_FOUND);
        if (status == 0 && auto_confirmed && fan_keys(connection, i, &keys) == 0) {
            // Clear the residual target only after reading back automatic mode
            // and a released global override. Transport acceptance alone is
            // insufficient: an ignored mode write must never become manual 0.
            status = write_target(connection, &keys, 0);
            if (status && !first) first = status;
        }
    }
    for (unsigned attempt = 0; attempt < 20; attempt++) {
        int32_t status = verify_automatic(connection, snapshot);
        if (!status) return 0;
        if (attempt < 19) usleep(100000);
    }
    return first ? first : FC_SMC_VERIFY_FAILED;
}

static _Thread_local FC_FanDiagnostic fan_diagnostic;

FC_FanDiagnostic fc_smc_fans_last_diagnostic(void) { return fan_diagnostic; }

static double fan_monotonic_seconds(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return now.tv_sec + now.tv_nsec / 1e9;
}

static void fan_pause(double seconds, double deadline) {
    double remaining = deadline - fan_monotonic_seconds();
    if (remaining > 0) usleep((useconds_t)ceil(fmin(seconds, remaining) * 1000000));
}

static void capture_fan_failure(uint32_t connection, unsigned index, const FC_FanKeys *keys,
                                int phase, int32_t status, double requested) {
    fan_diagnostic = (FC_FanDiagnostic){ .phase = phase, .fan_index = (int32_t)index,
        .status = status, .requested_rpm = requested };
    if (keys) {
        fan_diagnostic.has_mode = read_scalar(connection, keys->mode_key, &fan_diagnostic.mode, NULL) == 0;
        fan_diagnostic.has_target = read_scalar(connection, keys->target_key, &fan_diagnostic.target_rpm, NULL) == 0;
    }
    fan_diagnostic.has_override = read_scalar(connection, "Ftst", &fan_diagnostic.override_value, NULL) == 0;
}

static int32_t read_manual_state(uint32_t connection, const FC_FanKeys *keys, double requested,
                                  int *phase) {
    double mode, target;
    int32_t status = read_scalar(connection, keys->mode_key, &mode, NULL);
    *phase = FC_FAN_PHASE_VERIFY_MODE;
    if (status) return status;
    if (mode != 1) return FC_SMC_VERIFY_FAILED;
    status = read_scalar(connection, keys->target_key, &target, NULL);
    *phase = FC_FAN_PHASE_VERIFY_TARGET;
    if (status) return status;
    return fabs(target - requested) <= 1 ? 0 : FC_SMC_VERIFY_FAILED;
}

static int32_t wait_manual_state(uint32_t connection, const FC_FanKeys *keys, double requested,
                                  double deadline, int *phase) {
    int32_t status = FC_SMC_VERIFY_FAILED;
    // Accepted writes may settle asynchronously. Poll readback without
    // repeatedly resetting the target's own settling interval.
    for (unsigned observation = 0; observation < 6 && fan_monotonic_seconds() < deadline; observation++) {
        status = read_manual_state(connection, keys, requested, phase);
        if (!status) return 0;
        if (observation < 5) fan_pause(0.1, deadline);
    }
    return status;
}

static int32_t apply_manual_target(uint32_t connection, const FC_FanKeys *keys, double rpm,
                                    double minimum, double maximum, double deadline, int *phase) {
    *phase = FC_FAN_PHASE_INITIAL_TARGET;
    if (!isfinite(rpm) || rpm <= 0 || rpm < minimum || rpm > maximum) return FC_SMC_INVALID_ARGUMENT;
    if (fan_monotonic_seconds() >= deadline) return FC_SMC_VERIFY_FAILED;
    // Some MacBooks report an automatic target of zero and accept Tg only
    // after Md=1. Requiring an automatic-mode preload prevents those machines
    // from ever reaching manual control. Send the validated positive target
    // immediately after mode, with no sleep or read between the two writes.
    *phase = FC_FAN_PHASE_DIRECT_MODE;
    int32_t mode_status = write_byte(connection, keys->mode_key, 1);
    *phase = FC_FAN_PHASE_TARGET;
    int32_t target_status = write_target(connection, keys, rpm);
    int32_t status;
    if (mode_status || target_status) {
        // Certain firmware reports a write error after applying its value.
        // Readback may prove success; otherwise return immediately to rollback
        // rather than waiting in a possibly manual, unconfirmed target state.
        status = read_manual_state(connection, keys, rpm, phase);
        if (status) return target_status ? target_status : mode_status;
    } else {
        status = wait_manual_state(connection, keys, rpm, deadline, phase);
        if (status) return status;
    }
    if (fan_monotonic_seconds() + 0.1 >= deadline) return FC_SMC_VERIFY_FAILED;
    usleep(100000);
    return read_manual_state(connection, keys, rpm, phase);
}

static int32_t acquire_fan_override(uint32_t connection, double deadline, int *phase) {
    // Ftst affects the whole machine. The caller must first restore and verify
    // every fan as automatic, since the handover may reset their target keys.
    *phase = FC_FAN_PHASE_OVERRIDE;
    double forced = 0;
    int32_t status = read_scalar(connection, "Ftst", &forced, NULL);
    if (status) return status;
    if (forced != 0 && forced != 1) return FC_SMC_INVALID_RESPONSE;
    if (forced == 0) {
        for (unsigned attempt = 0; attempt < 10 && fan_monotonic_seconds() < deadline; attempt++) {
            status = write_byte(connection, "Ftst", 1);
            if (!status) {
                status = read_scalar(connection, "Ftst", &forced, NULL);
                if (!status && forced == 1) break;
                if (!status) status = FC_SMC_VERIFY_FAILED;
            }
            if (attempt < 9) fan_pause(0.05, deadline);
        }
        if (status || forced != 1) return status ? status : FC_SMC_VERIFY_FAILED;
        if (fan_monotonic_seconds() + 0.5 >= deadline) return FC_SMC_VERIFY_FAILED;
        usleep(500000);
    }
    return 0;
}

int32_t fc_smc_fans_manual(uint32_t connection, double rpm, FC_FanSnapshot *snapshot) {
    fan_diagnostic = (FC_FanDiagnostic){ .phase = FC_FAN_PHASE_PREFLIGHT, .fan_index = -1,
        .requested_rpm = isfinite(rpm) ? rpm : 0 };
    if (geteuid() != 0) return FC_SMC_PERMISSION_REQUIRED;
    if (!snapshot || !isfinite(rpm) || rpm <= 0) return FC_SMC_INVALID_ARGUMENT;
    FC_FanSnapshot before;
    int32_t status = fc_smc_fans_probe(connection, &before);
    if (status) { fan_diagnostic.status = status; return status; }
    FC_FanKeys keys[FC_FAN_LIMIT];
    for (unsigned i = 0; i < before.count; i++) {
        // Complete validation before the first write; never independently clamp.
        if (rpm < before.fans[i].minimum_rpm || rpm > before.fans[i].maximum_rpm) {
            fan_diagnostic.fan_index = (int32_t)i;
            fan_diagnostic.status = FC_SMC_INVALID_ARGUMENT;
            return FC_SMC_INVALID_ARGUMENT;
        }
        status = fan_keys(connection, i, &keys[i]);
        if (status) { fan_diagnostic.status = status; return status; }
        if (keys[i].target_info.data_type == FC_FOURCC('f','p','e','2') && rpm > 16383.75)
            return FC_SMC_INVALID_ARGUMENT;
    }
    // Share one budget for control waits across all fans; rollback has its own
    // bounded restoration. A blocked IPC is handled by the separate watchdog.
    double deadline = fan_monotonic_seconds() + 8;
    unsigned failed_index = 0;
    int phase = FC_FAN_PHASE_DIRECT_MODE;
    for (unsigned i = 0; i < before.count; i++) {
        failed_index = i;
        status = apply_manual_target(connection, &keys[i], rpm, before.fans[i].minimum_rpm,
                                     before.fans[i].maximum_rpm, deadline, &phase);
        if (status) goto handover;
    }
    goto verify;

handover: {
    // A MacBook in system mode may reject Md until Ftst yields control. An
    // automatic Tg=0 is not a reason to abort before trying this handover.
    double forced;
    int32_t override_status = read_scalar(connection, "Ftst", &forced, NULL);
    if (override_status == FC_SMC_KEY_NOT_FOUND) goto failure;
    if (override_status || (forced != 0 && forced != 1)) {
        phase = FC_FAN_PHASE_OVERRIDE;
        status = override_status ? override_status : FC_SMC_INVALID_RESPONSE;
        goto failure;
    }
    phase = FC_FAN_PHASE_MODE_HANDOVER;
    status = fc_smc_fans_restore(connection, snapshot);
    if (status) goto failure;
    status = acquire_fan_override(connection, deadline, &phase);
    if (status) goto failure;

    // thermalmonitord may need several seconds to yield mode control. Retry
    // only a still-locked mode, under one shared deadline; an unconfirmed target
    // after entering manual instead rolls all fans back immediately.
    for (unsigned i = 0; i < before.count; i++) {
        failed_index = i;
        int applied = 0;
        for (unsigned attempt = 0; attempt < 80 && fan_monotonic_seconds() < deadline; attempt++) {
            status = apply_manual_target(connection, &keys[i], rpm, before.fans[i].minimum_rpm,
                                         before.fans[i].maximum_rpm, deadline, &phase);
            if (!status) { applied = 1; break; }
            if (phase == FC_FAN_PHASE_VERIFY_TARGET) goto failure;
            double mode;
            // A failed mode read is not proof that firmware is still locked.
            // Retry only confirmed automatic/system state; unknown state or
            // manual without a confirmed target must restore immediately.
            int32_t mode_status = read_scalar(connection, keys[i].mode_key, &mode, NULL);
            if (mode_status || (mode != 0 && mode != 3)) goto failure;
            if (fan_monotonic_seconds() < deadline) fan_pause(0.1, deadline);
        }
        if (!applied) goto failure;
    }
}
verify:
    status = fc_smc_fans_probe(connection, snapshot);
    if (status) {
        capture_fan_failure(connection, 0, &keys[0], FC_FAN_PHASE_VERIFY_MODE, status, rpm);
        goto rollback;
    }
    if (snapshot->count != before.count) {
        status = FC_SMC_INVALID_RESPONSE;
        capture_fan_failure(connection, 0, &keys[0], FC_FAN_PHASE_PREFLIGHT, status, rpm);
        goto rollback;
    }
    for (unsigned i = 0; i < snapshot->count; i++) {
        if (snapshot->fans[i].mode != 1 || fabs(snapshot->fans[i].target_rpm - rpm) > 1) {
            status = FC_SMC_VERIFY_FAILED;
            capture_fan_failure(connection, i, &keys[i], snapshot->fans[i].mode != 1 ?
                FC_FAN_PHASE_VERIFY_MODE : FC_FAN_PHASE_VERIFY_TARGET, status, rpm);
            goto rollback;
        }
    }
    fan_diagnostic = (FC_FanDiagnostic){0};
    return 0;
failure:
    capture_fan_failure(connection, failed_index, &keys[failed_index], phase,
                        status ? status : FC_SMC_VERIFY_FAILED, rpm);
    if (!status) status = FC_SMC_VERIFY_FAILED;
rollback:
    // Preserve the original failed readback even though rollback changes it.
    (void)fc_smc_fans_restore(connection, snapshot);
    return status;
}
