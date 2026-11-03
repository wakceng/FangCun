// Mock-only regression checks: all SMC transactions / watchdog signals are
// replaced below. This executable never requests authorization or writes hardware.
#include <IOKit/IOKitLib.h>
#include <stdio.h>
#include <math.h>
#include <stdlib.h>
#include <unistd.h>
#include <time.h>
static uid_t mock_euid(void);
static int no_sleep(useconds_t value);
static int mock_clock_gettime(clockid_t clock, struct timespec *value);
static kern_return_t mock_call(mach_port_t,uint32_t,const void *,size_t,void *,size_t *);
#define IOConnectCallStructMethod mock_call
#define geteuid mock_euid
#define usleep no_sleep
#define clock_gettime mock_clock_gettime
#include "../../Sources/SMCBridge/SMCBridge.c"
#undef IOConnectCallStructMethod
#undef geteuid
#undef usleep
#undef clock_gettime

typedef struct { char key[5]; uint32_t type, size; double value; } Item;
static Item items[32];
static unsigned item_count, writes, zero_manual, mode_zero_attempts;
static int nonroot, fail_actual, fail_count, ignore_auto_mode, fail_second_target;
static int mode_needs_override, target_needs_override, ignore_manual_mode, ignore_override, ignore_target, change_count;
static int target_needs_manual, override_resets_targets, override_required_fan;
static int target_error_after_apply, pending_mode_target, fail_mode_after_override, unknown_mode_after_override;
static unsigned mode_one_attempts, override_one_attempts, target_delay_reads, pending_target_reads;
static unsigned override_while_manual, zero_mode_transitions;
static double pending_target;
static double mock_now, unlock_delay, unlock_at;
static unsigned checks, metadata_mismatches;
static unsigned nonconsecutive_mode_targets;
static uid_t mock_euid(void) { return nonroot ? 501 : 0; }
static int no_sleep(useconds_t value) { mock_now += value / 1000000.0; return 0; }
static int mock_clock_gettime(clockid_t clock, struct timespec *value) {
    (void)clock;value->tv_sec=(time_t)mock_now;value->tv_nsec=(long)((mock_now-value->tv_sec)*1e9);return 0;
}
static Item *lookup(const char *key) { for(unsigned i=0;i<item_count;i++) if(!strcmp(items[i].key,key)) return &items[i]; return NULL; }
static void add(const char *key,uint32_t type,uint32_t size,double value) { Item *item=&items[item_count++]; strcpy(item->key,key); item->type=type; item->size=size; item->value=value; }
static void reset(unsigned fans) {
    item_count=writes=zero_manual=mode_zero_attempts=0;
    nonroot=fail_actual=fail_count=ignore_auto_mode=fail_second_target=0;
    mode_needs_override=target_needs_override=ignore_manual_mode=ignore_override=ignore_target=change_count=0;
    target_needs_manual=override_resets_targets=target_error_after_apply=fail_mode_after_override=unknown_mode_after_override=0;override_required_fan=-1;pending_mode_target=-1;
    mode_one_attempts=override_one_attempts=target_delay_reads=pending_target_reads=0;
    override_while_manual=zero_mode_transitions=0;
    mock_now=unlock_delay=0;unlock_at=-1;
    pending_target=0;
    last_validated_fan_count=0;
    add("FNum",FC_FOURCC('u','i','8',' '),1,fans);
    add("Ftst",FC_FOURCC('u','i','8',' '),1,0);
    for(unsigned i=0;i<fans;i++) {
        char key[5];
        fan_key(key,i,"Md");add(key,FC_FOURCC('u','i','8',' '),1,0);
        fan_key(key,i,"Tg");add(key,FC_FOURCC('f','l','t',' '),4,1700);
        fan_key(key,i,"Mn");add(key,FC_FOURCC('f','l','t',' '),4,1700);
        fan_key(key,i,"Mx");add(key,FC_FOURCC('f','l','t',' '),4,4500);
        fan_key(key,i,"Ac");add(key,FC_FOURCC('f','l','t',' '),4,1700);
    }
}
static kern_return_t mock_call(mach_port_t connection,uint32_t selector,const void *input,size_t insize,void *output,size_t *outsize) {
    (void)connection;(void)selector;(void)insize;
    const FC_SMCPacket *request=input;
    FC_SMCPacket *response=output;
    memset(response,0,sizeof(*response));*outsize=sizeof(*response);
    char key[5]={(char)(request->key>>24),(char)(request->key>>16),(char)(request->key>>8),(char)request->key,0};
    if(pending_mode_target>=0) {
        char expected[5];fan_key(expected,(unsigned)pending_mode_target,"Tg");
        if(request->command!=6||strcmp(key,expected))nonconsecutive_mode_targets++;
        pending_mode_target=-1;
    }
    Item *item=lookup(key);
    if(!item) {response->result=0x84;return 0;}
    if((fail_actual && strstr(key,"Ac")) || (fail_count && !strcmp(key,"FNum"))) return (kern_return_t)0xe00002bc;
    if(request->command==9) {response->info.size=item->size;response->info.type=item->type;return 0;}
    if(request->command==5) {
        if(fail_mode_after_override&&strstr(key,"Md")&&lookup("Ftst")->value==1)return (kern_return_t)0xe00002bc;
        if(strstr(key,"Tg") && pending_target_reads > 0 && --pending_target_reads == 0) item->value=pending_target;
        if(item->size==1) response->bytes[0]=(uint8_t)item->value;
        else if(item->type==FC_FOURCC('f','p','e','2')) {unsigned raw=(unsigned)lround(item->value*4);response->bytes[0]=raw>>8;response->bytes[1]=raw;}
        else {float scalar=item->value;memcpy(response->bytes,&scalar,4);}
        return 0;
    }
    if(request->command==6) {
        writes++;
        // A correct SMC write carries both the queried type and exact size.
        // Simulate accepted-but-ignored firmware writes for missing metadata.
        if(request->info.type!=item->type || request->info.size!=item->size) {metadata_mismatches++;return 0;}
        double value;
        if(item->size==1)value=request->bytes[0];
        else if(item->type==FC_FOURCC('f','p','e','2'))value=((unsigned)request->bytes[0]*256+request->bytes[1])/4.0;
        else {float scalar;memcpy(&scalar,request->bytes,4);value=scalar;}
        if(strstr(key,"Md") && value==0)mode_zero_attempts++;
        if(strstr(key,"Tg") && value==0) {char mode[5];fan_key(mode,(unsigned)(key[1]-'0'),"Md");if(lookup(mode)->value==1)zero_manual++;}
        if(ignore_auto_mode && strstr(key,"Md") && value==0)return 0;
        if(strstr(key,"Md") && value==1) {
            pending_mode_target=key[1]-'0';
            mode_one_attempts++;
            if(change_count)lookup("FNum")->value=2;
            int required=mode_needs_override&&(override_required_fan<0||key[1]=='0'+override_required_fan);
            if(ignore_manual_mode || (required&&(lookup("Ftst")->value!=1||mock_now<unlock_at)))return 0;
            char target[5];fan_key(target,(unsigned)(key[1]-'0'),"Tg");
            if(lookup(target)->value==0)zero_mode_transitions++;
        }
        if(!strcmp(key,"Ftst") && value==1) {
            override_one_attempts++;
            if(ignore_override)return 0;
            unlock_at=mock_now+unlock_delay;
            if(override_resets_targets) {
                for(unsigned i=0;i<item_count;i++) {
                    if(strstr(items[i].key,"Md")&&items[i].value==1)override_while_manual++;
                    if(strstr(items[i].key,"Tg"))items[i].value=0;
                }
            }
        }
        if(strstr(key,"Tg") && value>0) {
            if(ignore_target || (target_needs_override && lookup("Ftst")->value!=1))return 0;
            if(target_needs_manual) {
                char mode[5];fan_key(mode,(unsigned)(key[1]-'0'),"Md");
                if(lookup(mode)->value!=1)return 0;
            }
            if(target_delay_reads>0) {pending_target=value;pending_target_reads=target_delay_reads;return 0;}
        }
        if(strstr(key,"Tg") && value==0)pending_target_reads=0;
        if(fail_second_target && !strcmp(key,"F1Tg") && value>0) return (kern_return_t)0xe00002bc;
        item->value=value;
        if(unknown_mode_after_override&&strstr(key,"Md")&&value==1&&lookup("Ftst")->value==1)item->value=2;
        if(target_error_after_apply&&strstr(key,"Tg")&&value>0)response->result=0x87;
        return 0;
    }
    abort();
}
#define CHECK(x) do{checks++;if(!(x)){fprintf(stderr,"FAIL line%d: %s\n",__LINE__,#x);exit(1);}}while(0)
int main(void) {
    FC_FanSnapshot snapshot;
    reset(1);CHECK(fc_smc_fans_probe(1,&snapshot)==0);CHECK(snapshot.count==1);CHECK(writes==0);
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)==0);CHECK(snapshot.fans[0].mode==1);CHECK(snapshot.fans[0].target_rpm==2500);CHECK(zero_manual==0);
    CHECK(fc_smc_fans_restore(1,&snapshot)==0);CHECK(snapshot.fans[0].mode==0);CHECK(zero_manual==0);
    double invalid[]={0,-1,NAN,INFINITY,1699,4501};
    for(unsigned i=0;i<6;i++){reset(1);CHECK(fc_smc_fans_manual(1,invalid[i],&snapshot)!=0);CHECK(writes==0);}
    reset(2);lookup("F1Mn")->value=2000;lookup("F1Mx")->value=4000;CHECK(fc_smc_fans_manual(1,1800,&snapshot)!=0);CHECK(writes==0);
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)==0);CHECK(snapshot.count==2);CHECK(snapshot.fans[0].mode==1&&snapshot.fans[1].mode==1);
    reset(1);nonroot=1;CHECK(fc_smc_fans_manual(1,2500,&snapshot)==FC_SMC_PERMISSION_REQUIRED);CHECK(fc_smc_fans_restore(1,&snapshot)==FC_SMC_PERMISSION_REQUIRED);CHECK(writes==0);
    reset(1);CHECK(fc_smc_fans_manual(1,2500,&snapshot)==0);ignore_auto_mode=1;CHECK(fc_smc_fans_restore(1,&snapshot)!=0);CHECK(lookup("F0Md")->value==1);CHECK(lookup("F0Tg")->value==2500);CHECK(zero_manual==0);
    reset(1);CHECK(fc_smc_fans_manual(1,2500,&snapshot)==0);fail_actual=1;CHECK(fc_smc_fans_restore(1,&snapshot)!=0);CHECK(mode_zero_attempts>=1);CHECK(lookup("F0Md")->value==0);CHECK(zero_manual==0);
    reset(1);CHECK(fc_smc_fans_manual(1,2500,&snapshot)==0);fail_count=1;CHECK(fc_smc_fans_restore(1,&snapshot)!=0);CHECK(mode_zero_attempts>=1);CHECK(lookup("F0Md")->value==0);CHECK(zero_manual==0);
    reset(2);fail_second_target=1;CHECK(fc_smc_fans_manual(1,2500,&snapshot)!=0);CHECK(lookup("F0Md")->value==0);CHECK(lookup("F1Md")->value==0);CHECK(zero_manual==0);
    reset(1);lookup("F0Tg")->type=FC_FOURCC('f','p','e','2');lookup("F0Tg")->size=2;CHECK(fc_smc_fans_manual(1,2500,&snapshot)==0);CHECK(snapshot.fans[0].target_rpm==2500);
    // Transport accepts a manual-mode write, but firmware ignores it until
    // Ftst hands over control. The old implementation never took this path.
    reset(1);mode_needs_override=1;
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)==0);
    CHECK(snapshot.fans[0].mode==1&&snapshot.fans[0].target_rpm==2500);
    CHECK(mode_one_attempts>=2);CHECK(override_one_attempts==1);CHECK(zero_manual==0);
    reset(1);target_needs_override=1;
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)==0);
    CHECK(snapshot.fans[0].mode==1&&snapshot.fans[0].target_rpm==2500);
    CHECK(override_one_attempts==1);CHECK(zero_manual==0);
    // Delayed target readback settles by observation without repeated writes
    // continually restarting the device's update interval.
    reset(1);target_delay_reads=4;
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)==0);
    CHECK(snapshot.fans[0].target_rpm==2500);CHECK(override_one_attempts==0);
    reset(1);mode_needs_override=1;ignore_override=1;
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)!=0);
    FC_FanDiagnostic diagnostic=fc_smc_fans_last_diagnostic();
    CHECK(diagnostic.phase==FC_FAN_PHASE_OVERRIDE);CHECK(diagnostic.has_override&&diagnostic.override_value==0);
    CHECK(override_one_attempts==10);CHECK(mode_one_attempts<=1);CHECK(zero_manual==0);
    reset(1);ignore_manual_mode=1;
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)!=0);
    diagnostic=fc_smc_fans_last_diagnostic();
    CHECK(diagnostic.phase==FC_FAN_PHASE_VERIFY_MODE);CHECK(diagnostic.has_mode&&diagnostic.mode==0);
    CHECK(diagnostic.has_override&&diagnostic.override_value==1);
    CHECK(lookup("Ftst")->value==0);CHECK(lookup("F0Md")->value==0);CHECK(mode_one_attempts<=31);CHECK(zero_manual==0);
    reset(1);ignore_target=1;
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)!=0);
    diagnostic=fc_smc_fans_last_diagnostic();
    CHECK(diagnostic.phase==FC_FAN_PHASE_VERIFY_TARGET);CHECK(diagnostic.has_mode&&diagnostic.mode==1);
    CHECK(diagnostic.has_target&&diagnostic.target_rpm==0);CHECK(diagnostic.requested_rpm==2500);
    CHECK(lookup("F0Md")->value==0);CHECK(zero_manual==0);
    // A zero automatic target is allowed, but an ignored positive write must
    // not be accepted as success or retried in manual mode for the full lease.
    reset(1);lookup("F0Tg")->value=0;ignore_target=1;
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)!=0);
    diagnostic=fc_smc_fans_last_diagnostic();
    CHECK(diagnostic.phase==FC_FAN_PHASE_VERIFY_TARGET);CHECK(diagnostic.has_target&&diagnostic.target_rpm==0);
    CHECK(mode_one_attempts==2);CHECK(override_one_attempts==1);CHECK(zero_manual==0);
    CHECK(lookup("F0Md")->value==0);CHECK(lookup("Ftst")->value==0);CHECK(mock_now<2);
    // M1-class direct control: both fans can be stopped in automatic mode,
    // and Tg writes are accepted only after their own Md=1 transaction.
    reset(2);target_needs_manual=1;
    strcpy(lookup("Ftst")->key,"none");
    for(unsigned i=0;i<2;i++) {
        char key[5];fan_key(key,i,"Tg");lookup(key)->value=0;
        fan_key(key,i,"Mn");lookup(key)->value=0;
        fan_key(key,i,"Ac");lookup(key)->value=0;
        fan_key(key,i,"Md");lookup(key)->value=3;
    }
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)==0);
    CHECK(snapshot.count==2);CHECK(snapshot.fans[0].mode==1&&snapshot.fans[1].mode==1);
    CHECK(snapshot.fans[0].target_rpm==2500&&snapshot.fans[1].target_rpm==2500);
    CHECK(override_one_attempts==0);CHECK(zero_mode_transitions==2);CHECK(zero_manual==0);
    CHECK(fc_smc_fans_restore(1,&snapshot)==0);CHECK(snapshot.fans[0].mode==0&&snapshot.fans[1].mode==0);
    // A later fan's locked mode must restore every fan before global Ftst:
    // firmware is allowed to reset every Tg while handing control over.
    reset(2);mode_needs_override=1;override_required_fan=1;override_resets_targets=1;
    target_needs_manual=1;unlock_delay=3.8;
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)==0);
    CHECK(snapshot.fans[0].mode==1&&snapshot.fans[1].mode==1);
    CHECK(snapshot.fans[0].target_rpm==2500&&snapshot.fans[1].target_rpm==2500);
    CHECK(override_while_manual==0);CHECK(override_one_attempts==1);
    CHECK(mock_now>=3.8&&mock_now<8);CHECK(zero_manual==0);
    reset(2);mode_needs_override=1;override_required_fan=1;ignore_auto_mode=1;
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)!=0);
    CHECK(override_one_attempts==0);CHECK(lookup("F0Md")->value==1);
    CHECK(lookup("F0Tg")->value==2500);CHECK(zero_manual==0);
    // The shared deadline is independent of fan count and does not wait for
    // an override that never yields. Virtual sleeps keep this test immediate.
    reset(2);mode_needs_override=1;override_resets_targets=1;unlock_delay=20;
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)!=0);
    CHECK(mock_now>=7.9&&mock_now<=8.001);CHECK(override_one_attempts==1);
    CHECK(lookup("F0Md")->value==0&&lookup("F1Md")->value==0);
    CHECK(lookup("Ftst")->value==0);CHECK(override_while_manual==0);CHECK(zero_manual==0);
    // Target readback can lag briefly after mode-first writes; observe without
    // continually resetting that positive target's settling interval.
    reset(1);lookup("F0Tg")->value=0;target_needs_manual=1;target_delay_reads=4;
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)==0);
    CHECK(snapshot.fans[0].target_rpm==2500);CHECK(override_one_attempts==0);
    CHECK(mock_now>=0.3&&mock_now<1);CHECK(zero_manual==0);
    reset(1);lookup("F0Tg")->value=0;target_needs_manual=1;target_delay_reads=20;
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)!=0);
    CHECK(mock_now<2);CHECK(lookup("F0Md")->value==0);CHECK(lookup("F0Tg")->value==0);CHECK(zero_manual==0);
    // A reported size error may still apply the complete value. Only actual
    // matching mode/target readback can turn that transport result into success.
    reset(1);target_error_after_apply=1;
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)==0);
    CHECK(snapshot.fans[0].mode==1&&snapshot.fans[0].target_rpm==2500);CHECK(zero_manual==0);
    // A failed mode read after an ignored target is unknown state, not proof
    // of an automatic-mode lock. Do not keep retrying Md=1 for eight seconds.
    reset(1);lookup("F0Tg")->value=0;ignore_target=1;fail_mode_after_override=1;
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)!=0);
    diagnostic=fc_smc_fans_last_diagnostic();
    CHECK(!diagnostic.has_mode);CHECK(diagnostic.has_target&&diagnostic.target_rpm==0);
    CHECK(mode_one_attempts==2);CHECK(mock_now<2);
    CHECK(lookup("F0Md")->value==0);CHECK(lookup("Ftst")->value==0);CHECK(zero_manual==0);
    reset(1);lookup("F0Tg")->value=0;ignore_target=1;unknown_mode_after_override=1;
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)!=0);
    diagnostic=fc_smc_fans_last_diagnostic();
    CHECK(diagnostic.has_mode&&diagnostic.mode==2);CHECK(mode_one_attempts==2);CHECK(mock_now<2);
    CHECK(lookup("F0Md")->value==0);CHECK(lookup("Ftst")->value==0);CHECK(zero_manual==0);
    reset(2);lookup("FNum")->value=1;change_count=1;
    CHECK(fc_smc_fans_manual(1,2500,&snapshot)==FC_SMC_INVALID_RESPONSE);
    diagnostic=fc_smc_fans_last_diagnostic();CHECK(diagnostic.phase==FC_FAN_PHASE_PREFLIGHT);CHECK(zero_manual==0);
    CHECK(metadata_mismatches==0);
    CHECK(nonconsecutive_mode_targets==0);
    printf("Fan bridge mock checks passed (%u assertions); no real hardware access.\n",checks);
}
