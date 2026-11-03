#include "BrightnessDisplayMock.h"
#include <stdlib.h>

struct FCDisplayConnection { int unused; };
static uint16_t actual, maximum, target;
static int native_display, delay_reads, remaining_reads, failed_reads;
static int reads, writes, opens, closes;
static int32_t write_error;

void fc_brightness_mock_reset(void) {
    actual=target=5000; maximum=10000; native_display=1;
    delay_reads=remaining_reads=failed_reads=reads=writes=opens=closes=0;
    write_error=0;
}
void fc_brightness_mock_native(int value) {
    native_display=value; actual=target=value ? 5000 : 50; maximum=value ? 10000 : 100;
}
void fc_brightness_mock_delay_reads(int value) { delay_reads=value; }
void fc_brightness_mock_fail_reads(int value) { failed_reads=value; }
void fc_brightness_mock_write_error(int32_t value) { write_error=value; }
void fc_brightness_mock_external_target(uint16_t value, int delay) { target=value; remaining_reads=delay; }
int fc_brightness_mock_reads(void) { return reads; }
int fc_brightness_mock_writes(void) { return writes; }
int fc_brightness_mock_opens(void) { return opens; }
int fc_brightness_mock_closes(void) { return closes; }
int32_t fc_display_open(uint32_t id, FCDisplayConnection **connection) {
    (void)id;
    *connection=calloc(1,sizeof(**connection));
    opens++;
    return *connection ? 0 : FC_DISPLAY_BACKEND_UNAVAILABLE;
}
void fc_display_close(FCDisplayConnection *connection) { if(connection)closes++; free(connection); }
int fc_display_is_native(const FCDisplayConnection *connection) { return connection && native_display; }
int32_t fc_display_read(FCDisplayConnection *connection, uint16_t *current, uint16_t *upper) {
    if(!connection)return FC_DISPLAY_DISCONNECTED;
    reads++;
    if(failed_reads>0) { failed_reads--; return 1234; }
    if(remaining_reads>0)remaining_reads--; else actual=target;
    *current=actual; *upper=maximum;
    return 0;
}
int32_t fc_display_write(FCDisplayConnection *connection, uint16_t value) {
    if(!connection)return FC_DISPLAY_DISCONNECTED;
    writes++;
    if(write_error)return write_error;
    target=value; remaining_reads=delay_reads;
    return 0;
}
