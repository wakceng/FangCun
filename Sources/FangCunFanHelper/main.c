#include <SMCBridge.h>
#include <Security/Authorization.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <IOKit/IOMessage.h>
#include <stdatomic.h>
#include <mach/mach.h>
#include <limits.h>
#include <CoreFoundation/CoreFoundation.h>
#include <libproc.h>
#include <sys/proc_info.h>
#include <sys/wait.h>
#include <sys/time.h>
#include <sys/stat.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <unistd.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <time.h>
#include <math.h>
#include <grp.h>

// This executable has one private inherited Authorization Services pipe. It
// creates no socket, Mach service, installed file, arbitrary-key writer or shell.
// Its independent child is armed before the first write and can recover if this
// controller dies or hangs. That child itself crashing cannot be protected by a
// session-only transport; formal deployment needs a launchd watchdog.
static pthread_mutex_t hardware_lock = PTHREAD_MUTEX_INITIALIZER;
static uint32_t smc;
static int watchdog_fd = -1;
static int watchdog_ack = -1;
static pid_t watchdog_pid;
static pid_t parent_pid;
static struct proc_bsdinfo parent_identity;
static int owned_manual;
static double manual_target;
static double manual_deadline;
static int countdown_expired;
static int restore_failed;
static int sleeping;
static _Atomic io_connect_t power_port;

enum { WATCH_ARM = 1, WATCH_PING = 2, WATCH_DISARM = 3, WATCH_EXIT = 4, WATCH_READY = 5 };
static unsigned startup_thread_count;
static int watchdog_start_error;

// Run before any Security, CoreFoundation, IOKit, XPC or application-created
// thread. We never fork an initialized multithreaded framework process.
static int process_is_single_threaded(void) {
    thread_act_array_t threads = NULL;
    mach_msg_type_number_t count = 0;
    kern_return_t status = task_threads(mach_task_self(), &threads, &count);
    if (status != KERN_SUCCESS) { startup_thread_count = 0; return 0; }
    startup_thread_count = count;
    for (mach_msg_type_number_t i = 0; i < count; i++) mach_port_deallocate(mach_task_self(), threads[i]);
    vm_deallocate(mach_task_self(), (vm_address_t)threads, count * sizeof(thread_t));
    return count == 1;
}

static int startup_failure(int stage, int detail) {
    // A structured error survives the private pipe, unlike an unexplained EOF.
    // No manual write is possible on any of these startup paths.
    if (watchdog_fd >= 0) { close(watchdog_fd); watchdog_fd = -1; }
    if (watchdog_ack >= 0) { close(watchdog_ack); watchdog_ack = -1; }
    if (smc) { fc_smc_close(smc); smc = 0; }
    printf("{\"protocol\":1,\"ready\":false,\"stage\":%d,\"detail\":%d}\n", stage, detail);
    fflush(stdout);
    return stage;
}

static int emit_process_identity(void) {
    char line[80];
    int length = snprintf(line, sizeof(line), "{\"protocol\":1,\"pid\":%d}\n", getpid());
    size_t sent = 0;
    while (sent < (size_t)length) {
        ssize_t result = write(STDOUT_FILENO, line + sent, (size_t)length - sent);
        if (result < 0 && errno == EINTR) continue;
        if (result <= 0) return 0;
        sent += (size_t)result;
    }
    return 1;
}

static double monotonic_seconds(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return now.tv_sec + now.tv_nsec / 1e9;
}

static int restore_hardware(uint32_t connection) {
    FC_FanSnapshot snapshot;
    int result = FC_SMC_VERIFY_FAILED;
    for (unsigned attempt = 0; attempt < 3; attempt++) {
        result = fc_smc_fans_restore(connection, &snapshot);
        if (!result) break;
        if (attempt < 2) usleep(200000);
    }
    return result;
}

static int wait_byte(int fd, unsigned char *value, int timeout) {
    struct pollfd event = { fd, POLLIN, 0 };
    int ready;
    do { ready = poll(&event, 1, timeout); } while (ready < 0 && errno == EINTR);
    if (ready <= 0) return 0;
    ssize_t size;
    do { size = read(fd, value, 1); } while (size < 0 && errno == EINTR);
    return size == 1;
}

static int send_watchdog(unsigned char operation, int acknowledgement) {
    if (watchdog_fd < 0 || write(watchdog_fd, &operation, 1) != 1) return 0;
    if (!acknowledgement) return 1;
    unsigned char reply = 0;
    return wait_byte(watchdog_ack, &reply, 2000) && reply == operation;
}

static void watchdog_main(int commands, int acknowledgements, pid_t controller,
                          uint64_t birth_seconds, uint64_t birth_microseconds) {
    // The read-only startup diagnostic may run unprivileged. A real authorized
    // watchdog inherits EUID root and normalizes credentials before arming so
    // the invoking user cannot disable its protection using ordinary signals.
    if (geteuid() == 0) {
        gid_t root_group = 0;
        if (setgroups(1, &root_group) || setgid(0) || setuid(0) || getuid() != 0 || getgid() != 0) _exit(67);
    }
    uint32_t connection = 0;
    if (fc_smc_open(&connection)) _exit(71);
    unsigned char ready = WATCH_READY;
    if (write(acknowledgements, &ready, 1) != 1) { fc_smc_close(connection); _exit(70); }
    int armed = 0;
    int healthy = 1;
    for (;;) {
        unsigned char operation = 0;
        if (!wait_byte(commands, &operation, armed ? 12000 : -1)) break;
        if (operation == WATCH_ARM) {
            // Opening and probing this connection must succeed before arming.
            FC_FanSnapshot snapshot;
            if (fc_smc_fans_probe(connection, &snapshot)) { healthy = 0; break; }
            armed = 1;
            if (write(acknowledgements, &operation, 1) != 1) break;
        } else if (operation == WATCH_DISARM) {
            armed = 0;
            if (write(acknowledgements, &operation, 1) != 1) break;
        } else if (operation == WATCH_EXIT) break;
        else if (operation != WATCH_PING) break;
    }
    if (armed) {
        // An expired/hung controller must never resume a manual write after
        // watchdog restoration. Kill only this captured PID + birth identity,
        // before changing hardware; never use getppid(), which may become 1.
        struct proc_bsdinfo identity;
        if (proc_pidinfo(controller, PROC_PIDTBSDINFO, 0, &identity, sizeof(identity)) == sizeof(identity) &&
            identity.pbi_start_tvsec == birth_seconds && identity.pbi_start_tvusec == birth_microseconds)
            (void)kill(controller, SIGKILL);
        healthy = restore_hardware(connection) == 0;
    }
    fc_smc_close(connection);
    close(commands);
    close(acknowledgements);
    _exit(healthy ? 0 : 72);
}

static int start_watchdog(void) {
    int commands[2], acknowledgements[2];
    if (pipe(commands)) { watchdog_start_error = errno; return 0; }
    if (pipe(acknowledgements)) {
        watchdog_start_error = errno;
        close(commands[0]); close(commands[1]);
        return 0;
    }
    struct proc_bsdinfo identity;
    if (proc_pidinfo(getpid(), PROC_PIDTBSDINFO, 0, &identity, sizeof(identity)) != sizeof(identity)) {
        watchdog_start_error = errno;
        close(commands[0]); close(commands[1]); close(acknowledgements[0]); close(acknowledgements[1]);
        return 0;
    }
    // This is the already-authorized, already-loaded image. Do not copy and
    // re-exec an ad-hoc executable: macOS correctly rejects that new image.
    // Single-thread verification is an explicit precondition at each caller.
    int maximum_fd = getdtablesize();
    pid_t controller_pid = getpid();
    pid_t child = fork();
    if (child == 0) {
        for (int fd = 0; fd < maximum_fd; fd++) {
            if (fd != commands[0] && fd != acknowledgements[1] && fd != STDERR_FILENO) close(fd);
        }
        watchdog_main(commands[0], acknowledgements[1], controller_pid,
                      identity.pbi_start_tvsec, identity.pbi_start_tvusec);
    }
    close(commands[0]);
    close(acknowledgements[1]);
    if (child < 0) {
        watchdog_start_error = errno;
        close(commands[1]); close(acknowledgements[0]);
        return 0;
    }
    watchdog_pid = child;
    watchdog_fd = commands[1];
    watchdog_ack = acknowledgements[0];
    unsigned char ready = 0;
    if (!wait_byte(watchdog_ack, &ready, 5000) || ready != WATCH_READY) {
        int status = 0;
        pid_t exited = waitpid(child, &status, WNOHANG);
        watchdog_start_error = exited == child && WIFEXITED(status) ? WEXITSTATUS(status) : EIO;
        close(watchdog_fd); close(watchdog_ack);
        watchdog_fd = watchdog_ack = -1;
        return 0;
    }
    return 1;
}

static int parent_matches(void) {
    struct proc_bsdinfo current;
    if (proc_pidinfo(parent_pid, PROC_PIDTBSDINFO, 0, &current, sizeof(current)) != sizeof(current)) return 0;
    return current.pbi_uid == parent_identity.pbi_uid &&
        current.pbi_start_tvsec == parent_identity.pbi_start_tvsec &&
        current.pbi_start_tvusec == parent_identity.pbi_start_tvusec;
}

static int restore_owned(void) {
    if (!owned_manual) return restore_failed ? FC_SMC_VERIFY_FAILED : 0;
    int status = restore_hardware(smc);
    if (!status) {
        owned_manual = 0;
        manual_deadline = 0;
        restore_failed = 0;
        if (!send_watchdog(WATCH_DISARM, 1)) return FC_SMC_VERIFY_FAILED;
    } else restore_failed = 1;
    return status;
}

// Only the controller's hardware-locked paths access this deadline. Heartbeats
// never renew it, and the application does not have to stay responsive to expire.
static void start_countdown(unsigned seconds) {
    manual_deadline = seconds ? monotonic_seconds() + seconds : 0;
    countdown_expired = 0;
}

static int restore_expired_countdown(void) {
    if (!owned_manual || !manual_deadline || monotonic_seconds() < manual_deadline) return 0;
    countdown_expired = 1;
    return restore_owned();
}

static int parse_manual_request(const char *command, long *rpm, unsigned *seconds) {
    if (strncmp(command, "set ", 4) || command[4] < '0' || command[4] > '9') return 0;
    char *tail = NULL;
    errno = 0;
    long target = strtol(command + 4, &tail, 10);
    if (errno || target <= 0 || target > 40000) return 0;
    unsigned duration = 0;
    if (*tail) {
        if (*tail != ' ' || tail[1] < '0' || tail[1] > '9') return 0;
        errno = 0;
        long value = strtol(tail + 1, &tail, 10);
        if (errno || value < 1 || value > 86400) return 0;
        duration = (unsigned)value;
    }
    if (*tail) return 0;
    *rpm = target; *seconds = duration;
    return 1;
}

static void power_callback(void *context, io_service_t service, natural_t type, void *argument) {
    (void)context; (void)service;
    if (type == kIOMessageCanSystemSleep) {
        IOAllowPowerChange(power_port, (long)argument);
    } else if (type == kIOMessageSystemWillSleep) {
        pthread_mutex_lock(&hardware_lock);
        sleeping = 1;
        (void)restore_owned();
        pthread_mutex_unlock(&hardware_lock);
        IOAllowPowerChange(power_port, (long)argument);
    } else if (type == kIOMessageSystemHasPoweredOn) {
        pthread_mutex_lock(&hardware_lock);
        // Wake never reapplies a manual target. A restoration failure remains
        // explicit; readback/probe can retry only through the fixed auto verb.
        sleeping = 0;
        if (owned_manual) (void)restore_owned();
        pthread_mutex_unlock(&hardware_lock);
    }
}

static void *power_thread(void *unused) {
    (void)unused;
    IONotificationPortRef notifications = NULL;
    io_object_t notifier = 0;
    power_port = IORegisterForSystemPower(NULL, &notifications, power_callback, &notifier);
    if (!power_port || !notifications) return NULL;
    CFRunLoopAddSource(CFRunLoopGetCurrent(), IONotificationPortGetRunLoopSource(notifications), kCFRunLoopDefaultMode);
    CFRunLoopRun();
    return NULL;
}

static void print_reply(int status, const FC_FanSnapshot *snapshot) {
    printf("{\"status\":%d,\"owned\":%s,\"sleeping\":%s,\"fans\":[", status,
        owned_manual ? "true" : "false", sleeping ? "true" : "false");
    if (!status && snapshot) {
        for (unsigned i = 0; i < snapshot->count; i++) {
            const FC_FanReading *fan = &snapshot->fans[i];
            printf("%s{\"index\":%u,\"minimumRPM\":%.2f,\"maximumRPM\":%.2f,\"actualRPM\":%.2f,\"targetRPM\":%.2f,\"mode\":%d}",
                i ? "," : "", i, fan->minimum_rpm, fan->maximum_rpm, fan->actual_rpm, fan->target_rpm, fan->mode);
        }
    }
    printf("],\"countdownExpired\":%s,\"remainingSeconds\":", countdown_expired ? "true" : "false");
    if (owned_manual && manual_deadline) printf("%.3f", fmax(0, manual_deadline - monotonic_seconds()));
    else printf("null");
    if (status) {
        FC_FanDiagnostic diagnostic = fc_smc_fans_last_diagnostic();
        if (diagnostic.phase != FC_FAN_PHASE_NONE) {
            printf(",\"diagnostic\":{\"phase\":%d,\"fanIndex\":%d,\"status\":%d,\"requestedRPM\":%.2f,\"mode\":",
                diagnostic.phase, diagnostic.fan_index, diagnostic.status, diagnostic.requested_rpm);
            if (diagnostic.has_mode) printf("%.2f", diagnostic.mode); else printf("null");
            printf(",\"targetRPM\":");
            if (diagnostic.has_target) printf("%.2f", diagnostic.target_rpm); else printf("null");
            printf(",\"overrideValue\":");
            if (diagnostic.has_override) printf("%.2f", diagnostic.override_value); else printf("null");
            printf("}");
        }
    }
    printf("}\n");
    fflush(stdout);
}

int main(int argc, const char *argv[]) {
    if (argc == 2 && !strcmp(argv[1], "--diagnose-startup")) {
        // No authorization, credential changes or manual-mode commands. This
        // checks the actual runtime thread count and the fork/read-only path.
        if (!process_is_single_threaded()) return startup_failure(68, (int)startup_thread_count);
        if (!start_watchdog()) return startup_failure(70, watchdog_start_error);
        (void)send_watchdog(WATCH_EXIT, 0);
        close(watchdog_fd); close(watchdog_ack);
        watchdog_fd = watchdog_ack = -1;
        int status = 0;
        waitpid(watchdog_pid, &status, 0);
        printf("{\"singleThreaded\":true,\"watchdogReadOnly\":%s}\n",
               WIFEXITED(status) && WEXITSTATUS(status) == 0 ? "true" : "false");
        return WIFEXITED(status) ? WEXITSTATUS(status) : 70;
    }
    // This read-only mode supports development capability inspection. It does
    // not authorize, arm a watchdog, or contain a path to the write commands.
    if (argc == 2 && !strcmp(argv[1], "--probe")) {
        FC_FanSnapshot snapshot;
        int status = fc_smc_open(&smc);
        if (!status) status = fc_smc_fans_probe(smc, &snapshot);
        print_reply(status, status ? NULL : &snapshot);
        fc_smc_close(smc);
        return status ? 1 : 0;
    }
    signal(SIGPIPE, SIG_IGN);
    // AEP does not reap its child. Emit the PID before any failing startup
    // check so the app can wait for this exact process off the main thread.
    if (!emit_process_identity()) return 64;
    if (argc != 3 || strcmp(argv[1], "--authorized-session") || geteuid() != 0) return startup_failure(64, EACCES);
    char *end = NULL;
    long supplied = strtol(argv[2], &end, 10);
    if (!end || *end || supplied <= 1 || supplied > INT32_MAX) return startup_failure(64, EINVAL);
    parent_pid = (pid_t)supplied;
    if (proc_pidinfo(parent_pid, PROC_PIDTBSDINFO, 0, &parent_identity, sizeof(parent_identity)) != sizeof(parent_identity) ||
        parent_identity.pbi_uid != getuid()) return startup_failure(65, errno ? errno : EACCES);
    if (!process_is_single_threaded()) return startup_failure(68, (int)startup_thread_count);
    signal(SIGPIPE, SIG_IGN);
    signal(SIGTERM, SIG_DFL); // watchdog restores on abrupt controller death
    signal(SIGINT, SIG_DFL);
    if (!start_watchdog()) return startup_failure(70, watchdog_start_error);
    // Only the parent calls Security after fork. The child remains unarmed and
    // can only read until this reference is recovered and an explicit set
    // request later reaches the already-authorized controller.
    AuthorizationRef authorization = NULL;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    OSStatus authorization_status = AuthorizationCopyPrivilegedReference(&authorization, kAuthorizationFlagDefaults);
#pragma clang diagnostic pop
    if (authorization_status != errAuthorizationSuccess || !authorization)
        return startup_failure(66, authorization_status);
    // AEP starts with the invoking user's real UID. Once the explicit grant
    // and original caller identity have been checked, normalize this narrow
    // privileged session so that an ordinary same-user process cannot kill
    // both the controller and its independent watchdog during manual control.
    gid_t root_group = 0;
    if (setgroups(1, &root_group) || setgid(0) || setuid(0) || getuid() != 0 || getgid() != 0) return startup_failure(67, errno);
    int open_status = fc_smc_open(&smc);
    if (open_status) return startup_failure(71, open_status);
    pthread_t thread;
    int thread_status = pthread_create(&thread, NULL, power_thread, NULL);
    if (thread_status) return startup_failure(73, thread_status);
    // Require independent system power observation before enabling manual mode.
    for (unsigned i = 0; i < 20 && !power_port; i++) usleep(50000);
    if (!power_port) return startup_failure(73, ETIMEDOUT);
    setvbuf(stdout, NULL, _IONBF, 0);
    puts("{\"protocol\":1,\"ready\":true}");
    double last_client = monotonic_seconds();
    char command[65];
    size_t used = 0;
    for (;;) {
        if (!parent_matches()) break;
        pthread_mutex_lock(&hardware_lock);
        int expiry_status = restore_expired_countdown();
        pthread_mutex_unlock(&hardware_lock);
        if (expiry_status) break; // EOF also hands unconfirmed recovery to watchdog.
        int child_status = 0;
        if (waitpid(watchdog_pid, &child_status, WNOHANG) == watchdog_pid) break;
        if (!send_watchdog(WATCH_PING, 0)) break;
        struct pollfd input = { STDIN_FILENO, POLLIN, 0 };
        int ready = poll(&input, 1, 1000);
        if (ready < 0 && errno == EINTR) continue;
        if (ready < 0) break;
        if (!ready) {
            // Client sends heartbeats only while this authorized session exists.
            // Timeout is a crash/hang lease, not an automatic manual-mode timer.
            if (owned_manual && monotonic_seconds() - last_client > 10) break;
            continue;
        }
        char byte;
        ssize_t count = read(STDIN_FILENO, &byte, 1);
        if (count <= 0) break;
        if (byte != '\n') {
            if (used >= sizeof(command) - 1) break;
            command[used++] = byte;
            continue;
        }
        command[used] = 0;
        used = 0;
        last_client = monotonic_seconds();
        FC_FanSnapshot snapshot;
        memset(&snapshot, 0, sizeof(snapshot));
        int status = FC_SMC_INVALID_ARGUMENT;
        pthread_mutex_lock(&hardware_lock);
        status = restore_expired_countdown();
        if (status) {
            // Do not accept a fresh manual command after failed expiry recovery.
        } else if (!strcmp(command, "probe") || !strcmp(command, "heartbeat") || !strcmp(command, "cancel-timer")) {
            status = fc_smc_fans_probe(smc, &snapshot);
            if (!status && owned_manual) {
                for (unsigned i = 0; i < snapshot.count; i++) {
                    if (snapshot.fans[i].mode != 1 || fabs(snapshot.fans[i].target_rpm - manual_target) > 1) {
                        status = restore_owned();
                        if (!status) status = fc_smc_fans_probe(smc, &snapshot);
                        break;
                    }
                }
            }
            if (status && owned_manual) (void)restore_owned();
            if (!status && !strcmp(command, "cancel-timer") && owned_manual) start_countdown(0);
        } else if (!strcmp(command, "auto")) {
            status = restore_owned();
            if (!status) status = fc_smc_fans_probe(smc, &snapshot);
        } else if (!strncmp(command, "set ", 4)) {
            long rpm = 0; unsigned seconds = 0;
            status = FC_SMC_INVALID_ARGUMENT;
            if (parse_manual_request(command, &rpm, &seconds) && !sleeping && !restore_failed) {
                status = fc_smc_fans_probe(smc, &snapshot);
                if (!status && !owned_manual) {
                    for (unsigned i = 0; i < snapshot.count; i++) {
                        if (snapshot.fans[i].mode == 1) { status = FC_SMC_UNSUPPORTED_FAN; break; }
                    }
                }
                if (!status && !send_watchdog(WATCH_ARM, 1)) status = FC_SMC_VERIFY_FAILED;
                if (!status) {
                    owned_manual = 1; // armed before any hardware-changing call
                    status = fc_smc_fans_manual(smc, (double)rpm, &snapshot);
                    if (status) (void)restore_owned();
                    else {
                        manual_target = (double)rpm;
                        start_countdown(seconds); // Begin only after successful hardware readback.
                    }
                }
            }
        } else {
            status = FC_SMC_INVALID_ARGUMENT;
        }
        print_reply(status, status ? NULL : &snapshot);
        last_client = monotonic_seconds();
        pthread_mutex_unlock(&hardware_lock);
    }
    pthread_mutex_lock(&hardware_lock);
    int restored = restore_owned();
    pthread_mutex_unlock(&hardware_lock);
    if (!restored) send_watchdog(WATCH_EXIT, 0);
    // EOF leaves an armed watchdog responsible for another bounded restoration
    // attempt if the controller was unable to verify automatic mode itself.
    close(watchdog_fd);
    close(watchdog_ack);
    fc_smc_close(smc);
    AuthorizationFree(authorization, kAuthorizationFlagDefaults);
    return restored ? 74 : 0;
}
