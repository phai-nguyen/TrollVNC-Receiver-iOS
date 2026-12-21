#include "../Sources/TV130Ring.h"
#include "../Sources/TV132Probe.h"
#include <assert.h>
#include <stdio.h>
#include <pthread.h>
#include <sched.h>

static TV130Ring ring;
static float l[4096], r[4096];
static int16_t pcm[2*882];
static void fill(uint64_t t,unsigned n) {
    for(unsigned i=0;i<n;i++) {
        pcm[i*2]=(int16_t)(1+(t+i)%30000);
        pcm[i*2+1]=-pcm[i*2];
    }
}
static bool feed(uint64_t t,unsigned n) {
    unsigned peak=0;
    fill(t,n);
    bool ok=tv130Push(&ring,pcm,n,&peak);
    if(ok) assert(peak>0);
    return ok;
}
static void check(uint64_t t,unsigned n) {
    for(unsigned i=0;i<n;i++) {
        assert(l[i]==(1+(t+i)%30000)/32768.f);
        assert(r[i]==-l[i]);
    }
}
static void transitions(void) {
    tv130Init(&ring);
    assert(!tv130Pull(&ring,l,r,512) && !ring.underruns);
    assert(feed(0,352));
    assert(!tv130Pull(&ring,l,r,512) && !ring.underruns);
    for(int i=1;i<6;i++) assert(feed(352*i,352));
    assert(tv130Pull(&ring,l,r,512)==512); check(0,512);
    tv130Flush(&ring);
    assert(!tv130Queued(&ring));
    for(int i=0;i<6;i++) assert(feed(9000+352*i,352));
    assert(tv130Pull(&ring,l,r,4096)==2112); check(9000,2112);
    for(int i=2112;i<4096;i++) assert(!l[i] && !r[i]);
    assert(ring.underruns==1 && ring.missing==4096-2112);
    assert(!tv130Pull(&ring,l,r,512) && ring.underruns==1);
    for(unsigned i=0;i<10;i++) assert(feed(882*i,882));
    assert(!feed(0,1));
    assert(tv130Queued(&ring)==8820);
    assert(tv130Pull(&ring,l,r,4096)==4096); check(0,4096);
    assert(feed(8820,882));
    tv130Flush(&ring);
    assert(!tv130Pull(&ring,l,r,512));
    assert(!ring.running && !tv130Queued(&ring));
}
// 44.1 kHz, ALAC blocks of 352, delivery in bursts and changing render sizes.
// Simulated speaker-completion notifications never arrive.
static void steady(void) {
    tv130Init(&ring);
    unsigned sizes[]={128,256,441,512,1024,471,469,940};
    uint64_t in=0,out=0;
    for(int i=0;out<60*44100;i++) {
        while(in-out<5000) {assert(feed(in,352));in+=352;}
        unsigned n=sizes[i%8];
        assert(tv130Pull(&ring,l,r,n)==n); check(out,n);out+=n;
        assert(tv130Queued(&ring)==in-out);
    }
    assert(!ring.underruns && !ring.missing && ring.rendered==out);
    printf("PASS 60s simulated, %llu rendered, 0 underruns\n",(unsigned long long)out);
}
enum { packets=3000 };
static void *producer(void *unused) {
    (void)unused;
    for(unsigned i=0;i<packets;i++) while(!feed(i*352,352)) sched_yield();
    return NULL;
}
static void concurrent(void) {
    tv130Init(&ring);
    pthread_t th;
    assert(!pthread_create(&th,NULL,producer,NULL));
    for(unsigned i=0;i<packets;i++) {
        while(tv130Queued(&ring)<(i?352:2112)) sched_yield();
        assert(tv130Pull(&ring,l,r,352)==352); check(i*352,352);
    }
    assert(!pthread_join(th,NULL) && !tv130Queued(&ring));
    assert(!ring.underruns);
}
static void probe(void) {
    TV132Probe p;
    tv132Init(&p);
    float left[4]={0},right[4]={0};
    tv132Arm(&p,1000);
    TV132Tokens stale=tv132Read(&p);
    tv132Observe(&p,stale,left,right,0,1400);
    assert(tv132Since(tv132Read(&p).pull,1000)<0);
    tv132Observe(&p,stale,left,right,4,2000);
    assert(tv132Since(tv132Read(&p).pull,1000)==1);
    assert(tv132Since(tv132Read(&p).signal,1000)<0);
    right[3]=0.5f;
    tv132Observe(&p,tv132Read(&p),left,right,4,3000);
    assert(tv132Since(tv132Read(&p).signal,1000)==2);
    tv132Arm(&p,0);
    tv132Arm(&p,4000);
    tv132Observe(&p,stale,left,right,4,5000);
    assert(tv132Since(tv132Read(&p).signal,4000)<0);
    tv132Observe(&p,tv132Read(&p),left,right,4,6000);
    assert(tv132Since(tv132Read(&p).pull,4000)==2);
    assert(tv132Since(tv132Read(&p).signal,4000)==2);
    puts("PASS mixer probe, silence, signal and stale render across FLUSH");
}
static void game(void) {
    tv134InitRing(&ring,true);
    assert(ring.limit==4410);
    // Prewarmed output stays silent until the player releases actual PCM.
    for (unsigned i=0;i<30;i++) assert(!tv130Pull(&ring,l,r,941));
    assert(!ring.underruns && ring.priming==30*941);
    for (unsigned i=0;i<5;i++) assert(feed(882*i,882));
    assert(!feed(4410,1) && tv130Queued(&ring)==4410);
    tv130Flush(&ring);
    assert(!tv130Pull(&ring,l,r,941) && !ring.running);
    unsigned sizes[]={941,940,471,128,256,441,512,1024};
    uint64_t in=0,out=0;
    for (unsigned i=0;out<60*44100;i++) {
        while (feed(in,352)) in+=352;
        assert(tv130Queued(&ring)==in-out && in-out<=4410);
        unsigned n=sizes[i%8];
        assert(tv130Pull(&ring,l,r,n)==n);
        check(out,n);
        out+=n;
    }
    assert(!ring.underruns && !ring.missing && ring.rendered==out);
    tv130Init(&ring);
    assert(ring.limit==8820);
    puts("PASS game250 prewarm, 100 ms PCM ceiling, FLUSH, 60s pull simulation, mode reset");
}
// 150 ms starts at the same mixer threshold as game250. Pressure can
// increase decode-ahead without ever pausing healthy audio to fill it.
static void adaptive(void) {
    tv135InitAdaptive(&ring);
    assert(tv135Limit(&ring)==4410 && !ring.level);
    for(int i=0;i<16;i++) assert(!tv130Pull(&ring,l,r,941));
    assert(!ring.boosts && !ring.underruns);
    for(unsigned i=0;i<5;i++) assert(feed(i*882,882));
    assert(!feed(4410,1));
    assert(tv130Pull(&ring,l,r,941)==941); check(0,941);
    tv135Network(&ring,1,0,0);
    assert(tv130Pull(&ring,l,r,941)==941); check(941,941);
    assert(!ring.level);
    tv135Network(&ring,4,0,0);
    assert(tv130Pull(&ring,l,r,941)==941); check(1882,941);
    assert(ring.level==1 && tv135Limit(&ring)==6174 && ring.boosts==1);
    tv135Network(&ring,0,2,0);
    assert(tv130Pull(&ring,l,r,941)==941); check(2823,941);
    assert(ring.level==2 && tv135Limit(&ring)==7938);
    tv135Network(&ring,0,0,1);
    assert(tv130Pull(&ring,l,r,941)==646); check(3764,646);
    assert(ring.level==2 && ring.boosts==2 && ring.underruns==1);
    assert(ring.missing==295 && !ring.running);
    // 120 ms refill. At 119.98 ms, no sample may be consumed.
    for(unsigned i=0;i<5;i++) assert(feed(4410+i*882,882));
    assert(feed(8820,881));
    assert(!tv130Pull(&ring,l,r,441) && tv130Queued(&ring)==5291);
    assert(feed(9701,1));
    uint64_t in=9702,out=4410;
    for(unsigned i=1;i<=2000;i++) {
        while(feed(in,352)) in+=352;
        assert(tv130Pull(&ring,l,r,441)==441); check(out,441);
        out+=441;
        assert(ring.level==2-i/1000);
        assert(tv130Queued(&ring)==in-out);
    }
    assert(ring.underruns==1 && tv135Limit(&ring)==4410);
    // An actual short read also promotes the next refill without any hint.
    tv130Flush(&ring);
    assert(!tv130Pull(&ring,l,r,441));
    assert(feed(0,882) && feed(882,882));
    assert(tv130Pull(&ring,l,r,2048)==1764); check(0,1764);
    assert(ring.level==1 && ring.boosts==3);
    for(unsigned i=0;i<3;i++) assert(feed(i*882,882));
    assert(!tv130Pull(&ring,l,r,941));
    assert(feed(2646,882));
    assert(tv130Pull(&ring,l,r,941)==941); check(0,941);
    tv135Network(&ring,0,0,1);
    tv130Flush(&ring);
    assert(feed(8000,882) && feed(8882,882));
    assert(tv130Pull(&ring,l,r,941)==941); check(8000,941);
    assert(!ring.level && !ring.pressure && tv135Limit(&ring)==4410);
    tv134InitRing(&ring,true);
    tv135Network(&ring,8,9,4);
    assert(feed(0,882) && feed(882,882));
    assert(tv130Pull(&ring,l,r,2048)==1764);
    assert(!ring.level && !ring.boosts && !ring.pressure);
    assert(tv135Limit(&ring)==4410);
    puts("PASS game150 burst detection, bounded refill, decay, FLUSH and legacy isolation");
}

// 44.1 kHz virtual speaker. Arrivals are ALAC packets of 352 frames, the
// decoder is limited by the actual PCM ring. A network report every 32
// packets carries only the residual compressed backlog.
static unsigned backlogTrace(unsigned extraPackets, bool game150, unsigned burst) {
    if(game150) tv135InitAdaptive(&ring); else tv134InitRing(&ring,true);
    uint64_t in=0,consumed=0,output=0,next=32*352;
    unsigned peak=0;
    for (unsigned i=0; i<1200; ++i) {
        uint64_t arrived=(19+extraPackets)*352ULL + (output/(burst*352))*(burst*352);
        while(in+352<=arrived && feed(in,352)) {
            in+=352;
            if(in>=next) {
                next+=32*352;
                tv136Backlog(&ring,(unsigned)((arrived-in)*1000/44100));
            }
        }
        unsigned n=(unsigned)((i+1)*4704ULL/5-output);
        uint64_t start=ring.tail;
        assert(tv130Pull(&ring,l,r,n)==n);
        unsigned used=(unsigned)(ring.tail-start);
        assert(used>=n && used<=n+(3*n+99)/100);
        assert(ring.recovery.speed<=3);
        if(ring.recovery.speed==3) assert(tv130Queued(&ring)>=2646);
        if(ring.recovery.speed>peak) peak=ring.recovery.speed;
        // Exercise wraps and stereo alignment on the interpolating path.
        for(unsigned j=0;j<n;++j) {
            unsigned offset=j*used/n, fraction=j*used%n;
            float a=(1+(consumed+offset)%30000)/32768.f;
            float b=(1+(consumed+offset+1)%30000)/32768.f;
            float d=l[j]-(a+(b-a)*((float)fraction/n));
            assert(d<0.000001f && d>-0.000001f && r[j]==-l[j]);
        }
        output+=n; consumed+=used;
        assert(in-consumed==tv130Queued(&ring));
        assert(ring.rendered==output && ring.recovery.saved==consumed-output);
        if(output<2*44100) assert(!ring.recovery.saved);
    }
    assert(!ring.underruns && !ring.recovery.speed);
    unsigned remaining=(unsigned)(((19+extraPackets)*352ULL+output-consumed)*1000/44100);
    if(!game150 || !extraPackets) assert(!peak && !ring.recovery.saved && !ring.recovery.starts);
    else assert(peak==(extraPackets>=23 ? 3u : 2u) && ring.recovery.starts && remaining>=125 && remaining<=185);
    printf("PASS adaptive=%u burst=%u initial=%.1f ms final=%u ms recovered=%.1f ms underruns=0\n",
           (unsigned)game150,burst,(19+extraPackets)*352/44.1,remaining,ring.recovery.saved/44.1);
    return remaining;
}
static void runRecovery(unsigned ms, unsigned chunks, bool report) {
    for(unsigned i=0;i<chunks;++i) {
        while(feed(ring.head,352)) {}
        if(report && i%20==0) tv136Backlog(&ring,ms);
        assert(tv130Pull(&ring,l,r,441)==441);
    }
}
static void recovery(void) {
    backlogTrace(0,true,1);
    backlogTrace(13,true,1);
    backlogTrace(23,true,1);
    backlogTrace(23,true,4);
    backlogTrace(23,false,1);
    tv135InitAdaptive(&ring);
    runRecovery(55,240,true);
    assert(!ring.recovery.starts);
    runRecovery(230,19,true);
    assert(!ring.recovery.starts); // one observation is insufficient
    runRecovery(230,40,true);
    assert(ring.recovery.speed==3 && ring.recovery.saved);
    runRecovery(190,1,true);
    assert(ring.recovery.speed==3); // falling through 290 ms
    runRecovery(155,1,true);
    assert(ring.recovery.speed==2);
    runRecovery(230,1,true);
    assert(ring.recovery.speed==2); // isolated excursion
    runRecovery(230,1,true);
    assert(ring.recovery.speed==3);
    assert(tv136Extra(&ring.recovery,441,3000,false)<=9);
    assert(ring.recovery.speed==2); // has 40 ms but lacks 60 ms of reserve
    runRecovery(0,80,false); // stale estimates cannot drain PCM
    assert(!ring.recovery.speed);
    runRecovery(230,240,true);
    assert(ring.recovery.speed==3);
    tv135Network(&ring,0,0,1);
    runRecovery(230,1,true);
    assert(!ring.recovery.speed);
    runRecovery(230,150,true);
    assert(!ring.recovery.speed);
    runRecovery(230,90,true);
    assert(ring.recovery.speed==3);
    tv130Flush(&ring);
    assert(!tv130Pull(&ring,l,r,441));
    assert(!ring.recovery.speed && !ring.recovery.snapshot);
    runRecovery(230,240,true);
    assert(ring.recovery.speed==3);
    unsigned left=tv130Queued(&ring);
    while(left>3000) {
        assert(tv130Pull(&ring,l,r,941)==941);
        left=tv130Queued(&ring);
    }
    assert(tv130Pull(&ring,l,r,2048)==(left<2048?left:2048));
    assert(!ring.recovery.speed && tv130Queued(&ring)==(left<2048?0:left-2048));
    puts("PASS recovery hysteresis, freshness, loss, FLUSH and PCM reserve");
}

int main(void) {
    recovery();
    adaptive();
    game();
    probe();
    transitions(); steady(); concurrent();
    puts("PASS bounded PCM, prime, re-prime, zero-fill, FLUSH, concurrent wraparound");
}
