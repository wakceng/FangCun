#ifndef FANGCUN_DISPLAY_BRIDGE_H
#define FANGCUN_DISPLAY_BRIDGE_H

#include <stdint.h>

typedef struct FCDisplayConnection FCDisplayConnection;

enum {
    FC_DISPLAY_BACKEND_UNAVAILABLE = 0x30001,
    FC_DISPLAY_AMBIGUOUS = 0x30002,
    FC_DISPLAY_DISCONNECTED = 0x30003,
    FC_DISPLAY_INVALID_REPLY = 0x30004,
    FC_DISPLAY_UNSUPPORTED = 0x30005,
    FC_DISPLAY_INVALID_VALUE = 0x30006,
    FC_DISPLAY_NEEDS_READ = 0x30007
};

// Connections are confined to one serial queue. Opening never changes a setting.
int32_t fc_display_open(uint32_t display_id, FCDisplayConnection **connection);
void fc_display_close(FCDisplayConnection *connection);
// VCP Get queries are sent over I2C, but do not change monitor brightness.
int32_t fc_display_read(FCDisplayConnection *connection, uint16_t *current, uint16_t *maximum);
// Only the brightness VCP is exposed; no arbitrary I2C or VCP writes.
int32_t fc_display_write(FCDisplayConnection *connection, uint16_t value);
int fc_display_is_native(const FCDisplayConnection *connection);

#endif
