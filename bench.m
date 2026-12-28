#import <Cocoa/Cocoa.h>
#import <Syphon/Syphon.h>
#import <Syphon/SyphonSubclassing.h>
#import <os/lock.h>
#define MAGIC 0xC0FFEE42u
@interface CPUServer : SyphonServerBase @end
@implementation CPUServer @end
static uint64_t Now(void){ return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
static int cmp(const void *a,const void *b){ double x=*(double*)a,y=*(double*)b; return x<y?-1:x>y; }
static void stats(double *v,int n,double *mean,double *p50,double *p99,double *max){ if(!n){*mean=*p50=*p99=*max=0;return;} qsort(v,n,sizeof(double),cmp); double s=0; for(int i=0;i<n;i++) s+=v[i]; *mean=s/n; *p50=v[n/2]; *p99=v[(int)(n*0.99)]; *max=v[n-1]; }
#define CAP 400000
int main(int argc, char **argv){ @autoreleasepool {
  setvbuf(stdout,NULL,_IONBF,0);
  if (argc < 4) {
    fprintf(stderr,"Usage: %s <serve|receive> <name> <seconds>\n",argv[0]);
    fprintf(stderr,"Environment: FPS=<rate> THREAD=<main|bg> BUSY=<main-thread-ms>\n");
    return 64;
  }
  NSString *mode=@(argv[1]), *name=@(argv[2]); double secs=atof(argv[3]);
  if (![mode isEqual:@"serve"] && ![mode isEqual:@"receive"]) {
    fprintf(stderr,"Usage: %s <serve|receive> <name> <seconds>\n",argv[0]);
    return 64;
  }
  double fps = getenv("FPS") ? atof(getenv("FPS")) : 60; BOOL bg = getenv("THREAD") && !strcmp(getenv("THREAD"),"bg");
  int busy = getenv("BUSY") ? atoi(getenv("BUSY")) : 0;   // ms the main thread is blocked per loop
  static double cost[CAP], lat[CAP]; static int nc=0, nl=0;
  if ([mode isEqual:@"serve"]) {
    CPUServer *server = [[CPUServer alloc] initWithName:name options:nil];
    if (!server) { printf("SERVE FAILED\n"); return 2; }
    __block uint32_t counter=0; __block uint64_t first=0,last=0; __block int withClients=0;
    dispatch_queue_t q = bg ? dispatch_queue_create("bench.publish", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0)) : dispatch_get_main_queue();
    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, DISPATCH_TIMER_STRICT, q);
    dispatch_source_set_timer(t, DISPATCH_TIME_NOW, fps > 0 ? (uint64_t)(NSEC_PER_SEC/fps) : NSEC_PER_SEC*3600ull, 0);
    __block BOOL running = YES; __block dispatch_block_t again = nil;
    dispatch_block_t tick = ^{
      IOSurfaceRef s=[server newSurfaceForWidth:1920 height:1080 options:nil];
      IOSurfaceLock(s,0,NULL); uint32_t *p=IOSurfaceGetBaseAddress(s); p[0]=MAGIC; p[1]=++counter; uint64_t n=Now(); memcpy(p+2,&n,8); IOSurfaceUnlock(s,0,NULL);
      BOOL has = server.hasClients; uint64_t a=Now(); [server publish]; uint64_t b=Now(); CFRelease(s);
      if (has) { if(!first) first=a; last=a; withClients++; if (nc<CAP) cost[nc++]=(b-a)/1000.0; }
      if (fps <= 0 && running) dispatch_async(q, again);   // uncapped: publish again as soon as the queue gets back to us
    };
    again = tick;
    if (fps > 0) dispatch_source_set_event_handler(t, tick); else { dispatch_source_set_event_handler(t, ^{}); dispatch_async(q, tick); }
    dispatch_resume(t);
    NSDate *end=[NSDate dateWithTimeIntervalSinceNow:secs];
    while (end.timeIntervalSinceNow>0) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]]; if (busy) usleep(busy*1000); }
    running = NO; dispatch_source_cancel(t); dispatch_sync(q==dispatch_get_main_queue()? dispatch_get_global_queue(0,0) : q, ^{});
    double m,p50,p99,mx; stats(cost,nc,&m,&p50,&p99,&mx);
    printf("SEND thread=%s target=%.0f sent_fps=%.1f publish_us mean=%.0f p50=%.0f p99=%.0f max=%.0f\n", bg?"bg":"main", fps, withClients>1 ? (withClients-1)/((last-first)/1e9) : 0, m,p50,p99,mx);
    [server stop];
  } else {
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    __block int calls=0, bad=0, onMain=0; __block uint32_t lastN=0, firstN=0, uniq=0; __block uint64_t t0=0,t1=0;
    __block SyphonClientBase *client=nil; __block uint64_t prev=0; __block double gap=0; __block int seen=0;
    NSDate *end=[NSDate dateWithTimeIntervalSinceNow:secs];
    while (end.timeIntervalSinceNow>0) {
      if (!client) {
        NSDictionary *d=[[[SyphonServerDirectory sharedDirectory] serversMatchingName:name appName:nil] firstObject];
        if (d) client=[[SyphonClientBase alloc] initWithServerDescription:d options:nil newFrameHandler:^(SyphonClientBase *c){
            uint64_t now=Now(); IOSurfaceRef s=[c newSurface]; if(!s){ bad++; return; }
            IOSurfaceLock(s,kIOSurfaceLockReadOnly,NULL); uint32_t *p=IOSurfaceGetBaseAddress(s); uint32_t m=p[0], n=p[1]; uint64_t ts; memcpy(&ts,p+2,8); IOSurfaceUnlock(s,kIOSurfaceLockReadOnly,NULL); CFRelease(s);
            os_unfair_lock_lock(&lock);
            if (m!=MAGIC) bad++; calls++; if ([NSThread isMainThread]) onMain++;
            if (n>lastN) { seen++; if (seen>30) { uniq++; if(!firstN){firstN=n;t0=now;} else { double g=(now-prev)/1e6; if (g>gap) gap=g; } t1=now; if (nl<CAP && now>ts) lat[nl++]=(now-ts)/1e6; } lastN=n; prev=now; }
            os_unfair_lock_unlock(&lock); }];
      }
      [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]]; if (busy) usleep(busy*1000);
    }
    os_unfair_lock_lock(&lock); // no -stop: upstream can deadlock when stop races a frame handler
    double m,p50,p99,mx; stats(lat,nl,&m,&p50,&p99,&mx);
    printf("RECV busy_main_ms=%d recv_fps=%.1f missed=%d callbacks=%d on_main=%d bad=%d latency_ms mean=%.2f p50=%.2f p99=%.2f max=%.2f max_gap_ms=%.1f\n", busy, uniq>1 ? (uniq-1)/((t1-t0)/1e9) : 0, firstN ? (int)(lastN-firstN+1-uniq) : -1, calls, onMain, bad, m,p50,p99,mx, gap);
  }
} return 0; }
