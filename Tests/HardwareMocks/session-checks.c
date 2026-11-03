// Pipe/protocol-only checks. No Authorization Services function is invoked and
// no helper, root process or hardware connection is started by this executable.
#include "../../Sources/FanSessionBridge/FanSessionBridge.c"
#include <pthread.h>
#include <stdatomic.h>
#include <signal.h>
static unsigned checks;
#define CHECK(x) do{checks++;if(!(x)){fprintf(stderr,"FAIL %d:%s\n",__LINE__,#x);exit(1);}}while(0)
static _Atomic int keep_writing;
static int writer_fd;
static void *slow_reply(void *unused) {
    (void)unused;
    const char reply[] = "{\"protocol\":1,\"ready\":true}\n";
    for (unsigned i=0; i<sizeof(reply)-1 && keep_writing; i++) {
        if (write(writer_fd, reply+i, 1) != 1) break;
        usleep(10000);
    }
    return NULL;
}
int main(void) {
    pid_t process = 0;
    CHECK(parse_process_reply("{\"protocol\":1,\"pid\":1234}\n", &process) == 0);
    CHECK(process == 1234);
    CHECK(parse_process_reply("{\"protocol\":1,\"pid\":1}\n", &process) == EPROTO);
    CHECK(parse_process_reply("{\"protocol\":1,\"pid\":-9}\n", &process) == EPROTO);
    CHECK(parse_process_reply("{\"protocol\":1,\"pid\":999999999999999999999999}\n", &process) == EPROTO);
    CHECK(parse_process_reply("{\"protocol\":1,\"pid\":1234}junk\n", &process) == EPROTO);
    CHECK(parse_startup_reply("{\"protocol\":1,\"ready\":true}\n") == 0);
    CHECK(parse_startup_reply("{\"protocol\":1,\"ready\":false,\"stage\":68,\"detail\":2}\n") == FC_FAN_STARTUP_STAGE_BASE+68);
    CHECK(fc_fan_session_startup_error_detail() == 2);
    CHECK(parse_startup_reply("{\"protocol\":1,\"ready\":false,\"stage\":70,\"detail\":71}\n") == FC_FAN_STARTUP_STAGE_BASE+70);
    CHECK(fc_fan_session_startup_error_detail() == 71);
    CHECK(parse_startup_reply("{\"protocol\":1,\"ready\":true}") == EPROTO);
    CHECK(parse_startup_reply("{\"protocol\":1,\"ready\":false,\"stage\":1,\"detail\":0}\n") == EPROTO);
    CHECK(parse_startup_reply("{\"protocol\":1,\"ready\":false,\"stage\":70,\"detail\":71}junk\n") == EPROTO);
    CHECK(parse_startup_reply("untrusted diagnostic\n") == EPROTO);
    int stream[2]; CHECK(pipe(stream) == 0);
    const char ready[] = "{\"protocol\":1,\"ready\":true}\n";
    CHECK(write(stream[1], ready, sizeof(ready)-1) == sizeof(ready)-1);
    char result[128];
    CHECK(read_line(stream[0], result, sizeof(result), 100) == 0);
    CHECK(strcmp(result, ready) == 0);
    CHECK(read_line(stream[0], result, sizeof(result), 10) == ETIMEDOUT);
    CHECK(write(stream[1], "too long\n", 9) == 9);
    CHECK(read_line(stream[0], result, 4, 100) == EMSGSIZE);
    close(stream[0]);close(stream[1]);
    CHECK(pipe(stream) == 0);close(stream[1]);
    CHECK(read_line(stream[0], result, sizeof(result), 100) == EPIPE);close(stream[0]);
    CHECK(pipe(stream) == 0);writer_fd=stream[1];keep_writing=1;pthread_t writer;
    CHECK(pthread_create(&writer,NULL,slow_reply,NULL)==0);
    // An overall deadline must expire despite continuously arriving bytes.
    CHECK(read_line(stream[0],result,sizeof(result),35)==ETIMEDOUT);
    keep_writing=0;CHECK(pthread_join(writer,NULL)==0);close(stream[0]);close(stream[1]);
    // A real unprivileged test child validates exact-child cleanup. It only
    // exits; no helper startup, authorization, credential change or IOKit call.
    pid_t child = fork(); CHECK(child >= 0);
    if (child == 0) _exit(17);
    CHECK(start_helper_reaper(child) == 0);
    int reaped = 0;
    for (unsigned attempt = 0; attempt < 1000; attempt++) {
        siginfo_t information;
        memset(&information, 0, sizeof(information));
        if (waitid(P_PID, (id_t)child, &information, WEXITED | WNOHANG | WNOWAIT) < 0 && errno == ECHILD) {
            reaped = 1; break;
        }
        usleep(1000);
    }
    CHECK(reaped);
    printf("Fan session protocol mock checks passed (%u assertions); no authorization or hardware.\n",checks);
}
