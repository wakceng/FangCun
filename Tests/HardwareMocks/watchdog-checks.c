// Mock-only regression checks: all SMC transactions / watchdog signals are
// replaced below. This executable never requests authorization or writes hardware.
#include <SMCBridge.h>
#include <sys/types.h>
#include <sys/proc_info.h>
#include <libproc.h>
#include <signal.h>
#include <unistd.h>
#include <time.h>
static double fake_now;
static int fake_clock(clockid_t,struct timespec *);
static int32_t fake_open(uint32_t *);
static void fake_close(uint32_t);
static int32_t fake_probe(uint32_t,FC_FanSnapshot *);
static int32_t fake_restore(uint32_t,FC_FanSnapshot *);
static int32_t fake_manual(uint32_t,double,FC_FanSnapshot *);
static FC_FanDiagnostic fake_diagnostic(void);
static int fake_kill(pid_t,int);
static int fake_proc(int,int,uint64_t,void *,int);
static int fake_sleep(useconds_t);
static uid_t fake_euid(void);
#define fc_smc_open fake_open
#define fc_smc_close fake_close
#define fc_smc_fans_probe fake_probe
#define fc_smc_fans_restore fake_restore
#define fc_smc_fans_manual fake_manual
#define fc_smc_fans_last_diagnostic fake_diagnostic
#define kill fake_kill
#define proc_pidinfo fake_proc
#define usleep fake_sleep
#define geteuid fake_euid
#define clock_gettime fake_clock
#define main helper_main_not_invoked
#include "../../Sources/FangCunFanHelper/main.c"
#undef main
#undef fc_smc_open
#undef fc_smc_close
#undef fc_smc_fans_probe
#undef fc_smc_fans_restore
#undef fc_smc_fans_manual
#undef fc_smc_fans_last_diagnostic
#undef kill
#undef proc_pidinfo
#undef usleep
#undef geteuid
#undef clock_gettime
static int events,fail_probe,fail_restore,mismatch;
static unsigned checks;
static int32_t fake_open(uint32_t *connection){*connection=42;return 0;}
static void fake_close(uint32_t connection){(void)connection;}
static int32_t fake_probe(uint32_t connection,FC_FanSnapshot *snapshot){(void)connection;memset(snapshot,0,sizeof(*snapshot));snapshot->count=1;return fail_probe?1:0;}
static int32_t fake_restore(uint32_t connection,FC_FanSnapshot *snapshot){(void)connection;(void)snapshot;write(events,"R",1);return fail_restore?1:0;}
static int32_t fake_manual(uint32_t connection,double rpm,FC_FanSnapshot *snapshot){(void)connection;(void)rpm;(void)snapshot;abort();}
static FC_FanDiagnostic fake_diagnostic(void){return (FC_FanDiagnostic){0};}
static int fake_kill(pid_t pid,int signal){if(pid!=8765||signal!=SIGKILL)abort();write(events,"K",1);return 0;}
static int fake_proc(int pid,int flavor,uint64_t arg,void *buffer,int length){(void)flavor;(void)arg;if(pid!=8765||length!=sizeof(struct proc_bsdinfo))abort();struct proc_bsdinfo *info=buffer;memset(info,0,sizeof(*info));info->pbi_start_tvsec=mismatch?22:21;info->pbi_start_tvusec=43;return sizeof(*info);}
static int fake_sleep(useconds_t value){(void)value;return 0;}
static uid_t fake_euid(void){return 501;}
static int fake_clock(clockid_t clock,struct timespec *now){(void)clock;now->tv_sec=(time_t)fake_now;now->tv_nsec=(long)((fake_now-now->tv_sec)*1e9);return 0;}
#define CHECK(x) do{checks++;if(!(x)){fprintf(stderr,"FAIL %d:%s\n",__LINE__,#x);exit(1);}}while(0)
static void run(const unsigned char *operations,unsigned count,const char *expected,int exitcode){
    int command[2],ack[2],log[2];CHECK(pipe(command)==0);CHECK(pipe(ack)==0);CHECK(pipe(log)==0);
    pid_t child=fork();CHECK(child>=0);
    if(child==0){close(command[1]);close(ack[0]);close(log[0]);events=log[1];watchdog_main(command[0],ack[1],8765,21,43);}
    close(command[0]);close(ack[1]);close(log[1]);
    unsigned char startup = 0; CHECK(wait_byte(ack[0], &startup, 1000)); CHECK(startup == WATCH_READY);
    for(unsigned i=0;i<count;i++){
        CHECK(write(command[1],operations+i,1)==1);
        if(operations[i]==WATCH_ARM||operations[i]==WATCH_DISARM){unsigned char received=0;int ok=wait_byte(ack[0],&received,1000);if(fail_probe)CHECK(!ok);else{CHECK(ok);CHECK(received==operations[i]);}}
    }
    close(command[1]);close(ack[0]);
    char recorded[32]={0};size_t used=0;ssize_t got;
    while((got=read(log[0],recorded+used,sizeof(recorded)-1-used))>0)used+=(size_t)got;
    close(log[0]);int status;CHECK(waitpid(child,&status,0)==child);CHECK(WIFEXITED(status));CHECK(WEXITSTATUS(status)==exitcode);CHECK(strcmp(recorded,expected)==0);
}

static void test_countdown(void) {
    long rpm=0;unsigned seconds=0;
    CHECK(parse_manual_request("set 1800",&rpm,&seconds));CHECK(rpm==1800&&seconds==0);
    CHECK(parse_manual_request("set 1800 60",&rpm,&seconds));CHECK(rpm==1800&&seconds==60);
    CHECK(parse_manual_request("set 40000 86400",&rpm,&seconds));CHECK(rpm==40000&&seconds==86400);
    const char *invalid[]={"set 0 60","set -1 60","set +1800 60","set 40001 60","set 1800 0","set 1800 -1","set 1800 86401","set 1800 1.5","set 1800 60 extra","set 1800 60 ","set 1800  60","set 1800 +60","set 1800 9999999999999999999999","set 999999999999999999999999 60","set ","auto 60"};
    for(unsigned i=0;i<sizeof(invalid)/sizeof(*invalid);i++)CHECK(!parse_manual_request(invalid[i],&rpm,&seconds));

    int commands[2],ack[2],log[2];
    CHECK(pipe(commands)==0);CHECK(pipe(ack)==0);CHECK(pipe(log)==0);
    watchdog_fd=commands[1];watchdog_ack=ack[0];events=log[1];
    owned_manual=1;restore_failed=0;fail_restore=0;fake_now=100;
    start_countdown(60);CHECK(manual_deadline==160&&!countdown_expired);
    fake_now=159.5;CHECK(restore_expired_countdown()==0);CHECK(owned_manual&&manual_deadline==160);
    // No client heartbeat or UI tick is involved in expiry. A successful auto
    // readback disarms protection only after restoration has succeeded.
    unsigned char disarm=WATCH_DISARM;CHECK(write(ack[1],&disarm,1)==1);
    fake_now=160;CHECK(restore_expired_countdown()==0);CHECK(!owned_manual&&!manual_deadline&&countdown_expired);
    char byte=0;CHECK(read(log[0],&byte,1)==1&&byte=='R');
    CHECK(read(commands[0],&byte,1)==1&&byte==WATCH_DISARM);
    CHECK(restore_expired_countdown()==0);CHECK(!owned_manual&&countdown_expired);

    owned_manual=1;fake_now=200;start_countdown(60);CHECK(manual_deadline==260&&!countdown_expired);
    fake_now=210;start_countdown(120);CHECK(manual_deadline==330);
    fake_now=270;CHECK(restore_expired_countdown()==0);CHECK(owned_manual&&manual_deadline==330);
    start_countdown(0);CHECK(owned_manual&&!manual_deadline&&!countdown_expired);
    fake_now=10000;CHECK(restore_expired_countdown()==0);CHECK(owned_manual);

    start_countdown(1);fake_now+=1;fail_restore=1;
    CHECK(restore_expired_countdown()!=0);CHECK(owned_manual&&restore_failed&&countdown_expired&&manual_deadline>0);
    char failed[3];CHECK(read(log[0],failed,3)==3&&!memcmp(failed,"RRR",3));
    // A failed recovery retains the ownership and expired deadline; it never
    // presents an automatic mode or grants a fresh manual session.
    fail_restore=0;CHECK(write(ack[1],&disarm,1)==1);
    CHECK(restore_expired_countdown()==0);CHECK(!owned_manual&&!restore_failed&&!manual_deadline);
    CHECK(read(log[0],&byte,1)==1&&byte=='R');CHECK(read(commands[0],&byte,1)==1&&byte==WATCH_DISARM);

    close(commands[0]);close(commands[1]);close(ack[0]);close(ack[1]);close(log[0]);close(log[1]);
    watchdog_fd=watchdog_ack=-1;events=-1;
}
int main(void){
    const unsigned char arm[]={WATCH_ARM};const unsigned char clean[]={WATCH_ARM,WATCH_DISARM,WATCH_EXIT};
    run(NULL,0,"",0);
    run(arm,1,"KR",0);
    run(clean,3,"",0);
    mismatch=1;run(arm,1,"R",0);mismatch=0;
    fail_restore=1;run(arm,1,"KRRR",72);fail_restore=0;
    fail_probe=1;run(arm,1,"",72);
    fail_probe=0;test_countdown();
    printf("Independent fan watchdog mock checks passed (%u assertions); no auth, real signals or hardware.\n",checks);
}
