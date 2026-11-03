#include "../../Sources/DisplayBridge/include/DisplayBridge.h"

void fc_brightness_mock_reset(void);
void fc_brightness_mock_native(int native);
void fc_brightness_mock_delay_reads(int count);
void fc_brightness_mock_fail_reads(int count);
void fc_brightness_mock_write_error(int32_t code);
void fc_brightness_mock_external_target(uint16_t value, int delay);
int fc_brightness_mock_reads(void);
int fc_brightness_mock_writes(void);
int fc_brightness_mock_opens(void);
int fc_brightness_mock_closes(void);
