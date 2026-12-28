// Experiment: can a sandboxed app exchange NON-global IOSurfaces with an unsandboxed agent
// over a Mach service name the agent registers at run time under the app's group prefix?
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <mach/mach.h>
#import <servers/bootstrap.h>
#import <notify.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
enum { kPut = 1, kGet = 2, kReply = 3 };
typedef struct { mach_msg_header_t h; mach_msg_body_t b; mach_msg_port_descriptor_t p; } PortMsg;
typedef struct { mach_msg_header_t h; } ReqMsg;
typedef struct { PortMsg m; char trailer[128]; } RecvBuf;
static IOSurfaceRef MakeSurface(uint32_t magic) {
  NSDictionary *d = @{(id)kIOSurfaceWidth:@64,(id)kIOSurfaceHeight:@64,(id)kIOSurfaceBytesPerElement:@4}; // no kIOSurfaceIsGlobal
  IOSurfaceRef s = IOSurfaceCreate((__bridge CFDictionaryRef)d);
  IOSurfaceLock(s,0,NULL); uint32_t *p = IOSurfaceGetBaseAddress(s); p[0]=magic; p[1]=0; IOSurfaceUnlock(s,0,NULL); return s; }
static void Read(IOSurfaceRef s, uint32_t *magic, uint32_t *n) {
  IOSurfaceLock(s,kIOSurfaceLockReadOnly,NULL); uint32_t *p = IOSurfaceGetBaseAddress(s); *magic=p[0]; *n=p[1]; IOSurfaceUnlock(s,kIOSurfaceLockReadOnly,NULL); }
static kern_return_t SendPort(mach_port_t to, mach_msg_bits_t toDisp, mach_port_t port, int msgid) {
  PortMsg m = {0}; m.h.msgh_bits = MACH_MSGH_BITS_COMPLEX | MACH_MSGH_BITS(toDisp, 0); m.h.msgh_size = sizeof m;
  m.h.msgh_remote_port = to; m.h.msgh_id = msgid; m.b.msgh_descriptor_count = 1;
  m.p.name = port; m.p.disposition = MACH_MSG_TYPE_COPY_SEND; m.p.type = MACH_MSG_PORT_DESCRIPTOR;
  return mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, MACH_PORT_NULL, 2000, MACH_PORT_NULL); }
int main(int argc, char **argv) { @autoreleasepool {
  setvbuf(stdout,NULL,_IONBF,0);
  if (argc < 2) {
    fprintf(stderr,"Usage: %s <agent|send|recv|lookupid|notify> [arguments]\n",argv[0]);
    return 64;
  }
  NSString *mode = @(argv[1]); BOOL boxed = getenv("APP_SANDBOX_CONTAINER_ID") != NULL;
  mach_port_t self = mach_task_self();
  if ([mode isEqual:@"agent"]) {            // agent <name>... : unsandboxed, registers every name given
    mach_port_t set; mach_port_allocate(self, MACH_PORT_RIGHT_PORT_SET, &set);
    for (int i = 2; i < argc; i++) {
      mach_port_t rp; mach_port_allocate(self, MACH_PORT_RIGHT_RECEIVE, &rp); mach_port_insert_right(self, rp, rp, MACH_MSG_TYPE_MAKE_SEND);
      kern_return_t kr = bootstrap_register(bootstrap_port, argv[i], rp);
      printf("[agent] register %s -> %s\n", argv[i], kr ? bootstrap_strerror(kr) : "ok");
      mach_port_move_member(self, rp, set); }
    IOSurfaceRef own = MakeSurface(0xA6E27001); mach_port_t stored = IOSurfaceCreateMachPort(own);
    for (;;) { RecvBuf buf; memset(&buf,0,sizeof buf);
      if (mach_msg(&buf.m.h, MACH_RCV_MSG, 0, sizeof buf, set, 0, MACH_PORT_NULL)) continue;
      if (buf.m.h.msgh_id == kPut) { stored = buf.m.p.name; IOSurfaceRef s = IOSurfaceLookupFromMachPort(stored);
        uint32_t m=0,n=0; if (s) Read(s,&m,&n); printf("[agent] PUT: surface %s magic=%08x counter=%u\n", s?"mapped":"NOT MAPPED", m, n); }
      else if (buf.m.h.msgh_id == kGet) { kern_return_t kr = SendPort(buf.m.h.msgh_remote_port, MACH_MSG_TYPE_MOVE_SEND_ONCE, stored, kReply);
        printf("[agent] GET: reply %s\n", kr ? mach_error_string(kr) : "sent"); } }
  }
  if ([mode isEqual:@"lookupid"]) {         // control: by global ID, without ever holding the port
    if (argc < 3) { fprintf(stderr,"Usage: %s lookupid <IOSurface-id>\n",argv[0]); return 64; }
    IOSurfaceRef s = IOSurfaceLookup((IOSurfaceID)atoi(argv[2]));
    printf("[lookupid sandboxed=%d] IOSurfaceLookup(%s) -> %s\n", boxed, argv[2], s ? "FOUND (surface is reachable by ID)" : "NULL (not reachable by ID)"); return 0; }
  if ([mode isEqual:@"notify"]) {           // notify post|listen <name> : Darwin notifications across sandboxes, off the main thread
    if (argc < 4) { fprintf(stderr,"Usage: %s notify <post|listen> <name>\n",argv[0]); return 64; }
    if (!strcmp(argv[2],"post")) { for (int i=0;i<200;i++){ uint32_t r = notify_post(argv[3]); if (r) { printf("[notify post sandboxed=%d] status %u\n", boxed, r); return 1; } usleep(5000);} printf("[notify post sandboxed=%d] 200 posted\n", boxed); return 0; }
    __block int got = 0; int tok; uint32_t r = notify_register_dispatch(argv[3], &tok, dispatch_queue_create("n", 0), ^(int t){ got++; });
    sleep(3); printf("[notify listen sandboxed=%d] register status %u, received %d on a background queue (main thread asleep)\n", boxed, r, got); return 0; }
  if ([mode isEqual:@"send"] && argc < 4) { fprintf(stderr,"Usage: %s send <name> <seconds>\n",argv[0]); return 64; }
  if ([mode isEqual:@"recv"] && argc < 3) { fprintf(stderr,"Usage: %s recv <name>\n",argv[0]); return 64; }
  if (![mode isEqual:@"send"] && ![mode isEqual:@"recv"]) { fprintf(stderr,"Unknown mode: %s\n",argv[1]); return 64; }
  mach_port_t svc = MACH_PORT_NULL; kern_return_t kr = bootstrap_look_up(bootstrap_port, argv[2], &svc);
  printf("[%s sandboxed=%d] look up %s -> %s\n", argv[1], boxed, argv[2], kr ? bootstrap_strerror(kr) : "ok");
  if (kr) return 1;
  if ([mode isEqual:@"send"]) {             // send <name> <secs> : make a private surface, hand its port to the agent
    IOSurfaceRef s = MakeSurface(0x5E4D0001); mach_port_t p = IOSurfaceCreateMachPort(s);
    kr = SendPort(svc, MACH_MSG_TYPE_COPY_SEND, p, kPut);
    printf("[send sandboxed=%d] surface id=%u sent as port -> %s\n", boxed, IOSurfaceGetID(s), kr ? mach_error_string(kr) : "ok");
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:atof(argv[3])]; uint32_t n = 0;
    while (end.timeIntervalSinceNow > 0) { IOSurfaceLock(s,0,NULL); ((uint32_t *)IOSurfaceGetBaseAddress(s))[1] = ++n; IOSurfaceUnlock(s,0,NULL); usleep(10000); }
    return 0; }
  if ([mode isEqual:@"recv"]) {             // recv <name> : ask the agent for the stored surface
    mach_port_t reply; mach_port_allocate(self, MACH_PORT_RIGHT_RECEIVE, &reply);
    ReqMsg q = {0}; q.h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE); q.h.msgh_size = sizeof q;
    q.h.msgh_remote_port = svc; q.h.msgh_local_port = reply; q.h.msgh_id = kGet;
    RecvBuf buf; memset(&buf,0,sizeof buf);
    kr = mach_msg(&q.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof q, 0, MACH_PORT_NULL, 2000, MACH_PORT_NULL);
    if (!kr) kr = mach_msg(&buf.m.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof buf, reply, 2000, MACH_PORT_NULL);
    if (kr) { printf("[recv sandboxed=%d] no reply: %s\n", boxed, mach_error_string(kr)); return 1; }
    IOSurfaceRef s = IOSurfaceLookupFromMachPort(buf.m.p.name);
    if (!s) { printf("[recv sandboxed=%d] got a port but IOSurfaceLookupFromMachPort FAILED\n", boxed); return 1; }
    uint32_t m,a,b; Read(s,&m,&a); usleep(300000); Read(s,&m,&b);
    printf("[recv sandboxed=%d] surface mapped from port: id=%u magic=%08x counter %u -> %u (%s)\n", boxed, IOSurfaceGetID(s), m, a, b, b>a ? "live" : "static");
    return 0; }
} return 0; }
