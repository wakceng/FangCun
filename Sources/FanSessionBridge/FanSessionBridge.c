#include "FanSessionBridge.h"
#include <Security/Security.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <poll.h>
#include <errno.h>
#include <sys/stat.h>
#include <limits.h>
#include <time.h>
#include <pthread.h>
#include <sys/wait.h>

struct FC_FanSession { FILE *pipe; AuthorizationRef authorization; };
static _Thread_local int32_t startup_error_detail;

int32_t fc_fan_session_startup_error_detail(void) { return startup_error_detail; }

static int32_t parse_process_reply(const char *line, pid_t *pid) {
    const char prefix[] = "{\"protocol\":1,\"pid\":";
    if (strncmp(line, prefix, sizeof(prefix) - 1)) return EPROTO;
    char *end = NULL;
    errno = 0;
    long value = strtol(line + sizeof(prefix) - 1, &end, 10);
    if (errno || !end || strcmp(end, "}\n") || value <= 1 || value > INT_MAX) return EPROTO;
    *pid = (pid_t)value;
    return 0;
}

static void *reap_helper(void *context) {
    pid_t pid = *(pid_t *)context;
    free(context);
    int status;
    // One kernel wait for this session's exact child; no polling, signals,
    // global SIGCHLD handler, or wait for unrelated app-owned child processes.
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    return NULL;
}

static int32_t start_helper_reaper(pid_t pid) {
    pid_t *context = malloc(sizeof(*context));
    if (!context) return ENOMEM;
    *context = pid;
    pthread_attr_t attributes;
    pthread_attr_init(&attributes);
    pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    pthread_attr_setstacksize(&attributes, 64 * 1024);
    pthread_t thread;
    int status = pthread_create(&thread, &attributes, reap_helper, context);
    pthread_attr_destroy(&attributes);
    if (status) free(context);
    return status;
}

static int32_t parse_startup_reply(const char *hello) {
    if (!strcmp(hello, "{\"protocol\":1,\"ready\":true}\n")) return 0;
    int stage = 0, detail = 0, consumed = 0;
    if (sscanf(hello, "{\"protocol\":1,\"ready\":false,\"stage\":%d,\"detail\":%d}%n", &stage, &detail, &consumed) == 2 &&
        stage >= 64 && stage <= 79 && !strcmp(hello + consumed, "\n")) {
        startup_error_detail = detail;
        return FC_FAN_STARTUP_STAGE_BASE + stage;
    }
    return EPROTO;
}

static int32_t validate_helper(const char *path, const char *hash, const char *bundle) {
    if (!path || !hash || !bundle || strlen(hash) != 40 || path[0] != '/' || bundle[0] != '/') return EINVAL;
    char expected[PATH_MAX], resolved[PATH_MAX], bundle_real[PATH_MAX];
    if (!realpath(bundle, bundle_real)) return errno;
    if (snprintf(expected, sizeof(expected), "%s/Contents/Library/HelperTools/FangCunFanHelper", bundle_real) >= PATH_MAX ||
        !realpath(path, resolved) || strcmp(path, resolved) || strcmp(expected, resolved)) return EINVAL;
    struct stat metadata;
    if (lstat(path, &metadata) || !S_ISREG(metadata.st_mode) || metadata.st_uid != getuid() ||
        (metadata.st_mode & (S_IWGRP | S_IWOTH)) || !(metadata.st_mode & S_IXUSR)) return EACCES;
    CFURLRef bundleURL = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)bundle_real, strlen(bundle_real), true);
    CFURLRef helperURL = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)resolved, strlen(resolved), false);
    SecStaticCodeRef app = NULL, helper = NULL;
    OSStatus status = SecStaticCodeCreateWithPath(bundleURL, kSecCSDefaultFlags, &app);
    if (!status) status = SecStaticCodeCheckValidity(app, kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures, NULL);
    if (!status) status = SecStaticCodeCreateWithPath(helperURL, kSecCSDefaultFlags, &helper);
    if (!status) status = SecStaticCodeCheckValidity(helper, kSecCSStrictValidate | kSecCSCheckAllArchitectures, NULL);
    CFDictionaryRef info = NULL;
    if (!status) status = SecCodeCopySigningInformation(helper, kSecCSSigningInformation, &info);
    if (!status) {
        CFDataRef data = (CFDataRef)CFDictionaryGetValue(info, kSecCodeInfoUnique);
        if (!data || CFGetTypeID(data) != CFDataGetTypeID() || CFDataGetLength(data) != 20) status = errSecCSUnsigned;
        else {
            const UInt8 *bytes = CFDataGetBytePtr(data);
            char actual[41];
            for (unsigned i = 0; i < 20; i++) snprintf(actual + i * 2, 3, "%02x", bytes[i]);
            if (strcasecmp(actual, hash)) status = errSecCSReqFailed;
        }
    }
    if (info) CFRelease(info);
    if (app) CFRelease(app);
    if (helper) CFRelease(helper);
    if (bundleURL) CFRelease(bundleURL);
    if (helperURL) CFRelease(helperURL);
    return status;
}

static int read_line(int fd, char *reply, size_t length, int milliseconds) {
    if (!reply || length < 2) return EINVAL;
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    double deadline = now.tv_sec + now.tv_nsec / 1e9 + milliseconds / 1000.0;
    size_t used = 0;
    while (used < length - 1) {
        clock_gettime(CLOCK_MONOTONIC, &now);
        double remaining = deadline - (now.tv_sec + now.tv_nsec / 1e9);
        if (remaining <= 0) return ETIMEDOUT;
        milliseconds = (int)(remaining * 1000) + 1;
        struct pollfd wait = { .fd = fd, .events = POLLIN };
        int ready;
        do { ready = poll(&wait, 1, milliseconds); } while (ready < 0 && errno == EINTR);
        if (ready <= 0) return ready == 0 ? ETIMEDOUT : errno;
        ssize_t result = read(fd, reply + used, 1);
        if (result < 0 && errno == EINTR) continue;
        if (result <= 0) return result == 0 ? EPIPE : errno;
        if (reply[used++] == '\n') { reply[used] = 0; return 0; }

    }
    reply[used] = 0;
    return EMSGSIZE;
}

int32_t fc_fan_session_open(const char *path, const char *hash, const char *bundle,
                            FC_FanSession **output) {
    if (!output) return EINVAL;
    *output = NULL;
    startup_error_detail = 0;
    int32_t status = validate_helper(path, hash, bundle);
    if (status) return status;
    AuthorizationRef authorization = NULL;
    status = AuthorizationCreate(NULL, kAuthorizationEmptyEnvironment, kAuthorizationFlagDefaults, &authorization);
    if (status) return status;
    AuthorizationItem right = { kAuthorizationRightExecute, strlen(path), (void *)path, 0 };
    AuthorizationRights rights = { 1, &right };
    status = AuthorizationCopyRights(authorization, &rights, kAuthorizationEmptyEnvironment,
        kAuthorizationFlagInteractionAllowed | kAuthorizationFlagExtendRights | kAuthorizationFlagPreAuthorize, NULL);
    if (status) { AuthorizationFree(authorization, kAuthorizationFlagDestroyRights); return status; }
    // Revalidate after the user has finished the authorization dialog. This
    // narrows, but cannot eliminate, the path check/exec race in a user-writable
    // ad-hoc development bundle. Formal distribution must use SMAppService.
    status = validate_helper(path, hash, bundle);
    if (status) { AuthorizationFree(authorization, kAuthorizationFlagDestroyRights); return status; }
    char parent[32];
    snprintf(parent, sizeof(parent), "%d", getpid());
    char *arguments[] = { "--authorized-session", parent, NULL };
    FILE *pipe = NULL;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    status = AuthorizationExecuteWithPrivileges(authorization, path, kAuthorizationFlagDefaults, arguments, &pipe);
#pragma clang diagnostic pop
    if (status || !pipe) {
        AuthorizationFree(authorization, kAuthorizationFlagDestroyRights);
        return status ? status : EPIPE;
    }
    fcntl(fileno(pipe), F_SETNOSIGPIPE, 1);
    char hello[256];
    status = read_line(fileno(pipe), hello, sizeof(hello), 15000);
    pid_t child = -1;
    if (!status) status = parse_process_reply(hello, &child);
    if (!status) status = start_helper_reaper(child);
    if (!status) status = read_line(fileno(pipe), hello, sizeof(hello), 15000);
    if (!status) status = parse_startup_reply(hello);
    if (status) { fclose(pipe); AuthorizationFree(authorization, kAuthorizationFlagDestroyRights); return status; }
    FC_FanSession *session = calloc(1, sizeof(*session));
    if (!session) { fclose(pipe); AuthorizationFree(authorization, kAuthorizationFlagDestroyRights); return ENOMEM; }
    session->pipe = pipe;
    session->authorization = authorization;
    *output = session;
    return 0;
}

static int32_t request(FC_FanSession *session, const char *verb, int32_t rpm, uint32_t seconds,
                       char *reply, size_t reply_size) {
    if (!session || !session->pipe || !verb || !reply) return EINVAL;
    char command[64];
    if (!strcmp(verb, "set")) {
        if (rpm <= 0 || rpm > 40000) return EINVAL;
        if (seconds > 86400) return EINVAL;
        if (seconds) snprintf(command, sizeof(command), "set %d %u\n", rpm, seconds);
        else snprintf(command, sizeof(command), "set %d\n", rpm);
    } else if (!strcmp(verb, "probe") || !strcmp(verb, "auto") || !strcmp(verb, "heartbeat") || !strcmp(verb, "cancel-timer")) {
        snprintf(command, sizeof(command), "%s\n", verb);
    } else return EINVAL;
    int fd = fileno(session->pipe);
    size_t length = strlen(command), sent = 0;
    while (sent < length) {
        ssize_t result = write(fd, command + sent, length - sent);
        if (result < 0 && errno == EINTR) continue;
        if (result <= 0) return result == 0 ? EPIPE : errno;
        sent += (size_t)result;
    }
    return read_line(fd, reply, reply_size, 30000);
}

int32_t fc_fan_session_request(FC_FanSession *session, const char *verb, int32_t rpm,
                               char *reply, size_t reply_size) {
    return request(session, verb, rpm, 0, reply, reply_size);
}

int32_t fc_fan_session_request_timed(FC_FanSession *session, int32_t rpm, uint32_t seconds,
                                     char *reply, size_t reply_size) {
    if (!seconds || seconds > 86400 || rpm <= 0 || rpm > 40000) return EINVAL;
    return request(session, "set", rpm, seconds, reply, reply_size);
}

void fc_fan_session_close(FC_FanSession *session) {
    if (!session) return;
    if (session->pipe) fclose(session->pipe);
    if (session->authorization) AuthorizationFree(session->authorization, kAuthorizationFlagDestroyRights);
    free(session);
}
