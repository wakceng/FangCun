// Mock-only regression checks: all SMC transactions / watchdog signals are
// replaced below. This executable never requests authorization or writes hardware.
#include <SMCBridge.h>
#include <sys/types.h>
#include <sys/proc_info.h>
#include <libproc.h>
#include <signal.h>
#include <unistd.h>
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
int main(void){
    const unsigned char arm[]={WATCH_ARM};const unsigned char clean[]={WATCH_ARM,WATCH_DISARM,WATCH_EXIT};
    run(NULL,0,"",0);
    run(arm,1,"KR",0);
    run(clean,3,"",0);
    mismatch=1;run(arm,1,"R",0);mismatch=0;
    fail_restore=1;run(arm,1,"KRRR",72);fail_restore=0;
    fail_probe=1;run(arm,1,"",72);
    printf("Independent fan watchdog mock checks passed (%u assertions); no auth, real signals or hardware.\n",checks);
}
