#ifndef FANGCUN_SPACES_BRIDGE_H
#define FANGCUN_SPACES_BRIDGE_H

#include <ApplicationServices/ApplicationServices.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <stdint.h>

enum {
    FC_SPACES_OK = 0,
    FC_SPACES_UNAVAILABLE = 0x40001,
    FC_SPACES_INVALID_REPLY = 0x40002,
    FC_SPACES_INVALID_WINDOW = 0x40003
};

typedef struct {
    int32_t can_read_spaces;
    int32_t can_resolve_window;
} FCSpacesCapabilities;

// Loading and capability discovery do not change a window, Space or permission.
FCSpacesCapabilities fc_spaces_capabilities(void);

// Retained dictionaries: { display: CFString, spaces: CFArray, active?: CFNumber },
// each space being { id: CFNumber(uint64), type: CFNumber(int32) }.
// Display and Space array order is the order reported by WindowServer.
CFArrayRef _Nullable fc_spaces_copy_displays(int32_t * _Nullable status) CF_RETURNS_RETAINED;
CFArrayRef _Nullable fc_spaces_copy_window_spaces(CGWindowID window,
                                                 int32_t * _Nullable status) CF_RETURNS_RETAINED;
AXError fc_spaces_window_id(AXUIElementRef _Nonnull window, CGWindowID * _Nonnull identifier);
// PID of the indicated layer-zero window, or 0 if it cannot be identified.
int32_t fc_spaces_window_owner(CGWindowID window);

#endif
