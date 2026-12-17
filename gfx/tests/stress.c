/* Makes many short-lived contexts and counts failures: stress <count> <pause ms> <socket traffic 0|1> [fence pause ms].
 * Build with -DCAPSET=7 against gfx/prefix. Run it on the packaged virgl_render_server before every release. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <pthread.h>
#include <sys/socket.h>
#include <virglrenderer.h>
static double now(void){return clock_gettime_nsec_np(CLOCK_UPTIME_RAW)/1e6;}
static void wf(void*c,uint32_t f){} static void wcf(void*c,uint32_t a,uint32_t r,uint64_t f){}
/* what QEMU and other programs do all the time: pass descriptors over sockets and close them */
static void*churn(void*x){ for(;;){ int a[2],b[2]; if(socketpair(AF_UNIX,SOCK_STREAM,0,a))return 0; if(socketpair(AF_UNIX,SOCK_STREAM,0,b))return 0;
  char c=0; struct iovec io={&c,1}; union{char b[CMSG_SPACE(4)];struct cmsghdr h;}u; memset(&u,0,sizeof u); struct msghdr m={.msg_iov=&io,.msg_iovlen=1,.msg_control=u.b,.msg_controllen=sizeof u.b};
  struct cmsghdr*h=CMSG_FIRSTHDR(&m); h->cmsg_level=SOL_SOCKET;h->cmsg_type=SCM_RIGHTS;h->cmsg_len=CMSG_LEN(4); memcpy(CMSG_DATA(h),&b[0],4); sendmsg(a[0],&m,0);
  close(b[0]);close(b[1]);close(a[0]);close(a[1]); usleep(200);} }
static int lost; static void logcb(enum virgl_log_level_flags l,const char*m,void*u){ if(strstr(m,"fence channel: send failed"))lost++; if(getenv("SHOW"))fprintf(stderr,"[client] %s",m); }
int main(int argc,char**argv){
  int n=atoi(argv[1]), gap=atoi(argv[2]), noisy=atoi(argv[3]); static struct virgl_renderer_callbacks cb={.version=3,.write_fence=wf,.write_context_fence=wcf};
  if(virgl_renderer_init(&cb,VIRGL_RENDERER_NEPTUNE|VIRGL_RENDERER_RENDER_SERVER|VIRGL_RENDERER_ASYNC_FENCE_CB|VIRGL_RENDERER_THREAD_SYNC|VIRGL_RENDERER_NO_VIRGL,&cb))return 1;
  if(noisy){pthread_t t;pthread_create(&t,0,churn,0);}
  virgl_set_log_callback(logcb,0,0); int bad=0; double fe=argc>4?atof(argv[4]):0; double worst=0,sum=0;
  for(int i=0;i<n;i++){ char nm[32]; snprintf(nm,32,"p%d.exe",i); double a=now();
    int r=virgl_renderer_context_create_with_flags(10+i,CAPSET,strlen(nm),nm);
    struct virgl_renderer_resource_create_blob_args g={.res_handle=100+i,.ctx_id=10+i,.blob_mem=VIRGL_RENDERER_BLOB_MEM_HOST3D,.blob_flags=VIRGL_RENDERER_BLOB_FLAG_USE_MAPPABLE,.blob_id=0,.size=1<<20};
    int r2=virgl_renderer_resource_create_blob(&g); a=now()-a; if(i){sum+=a; if(a>worst)worst=a;}
    if(fe&&!r&&!r2){ for(int k=0;k<3;k++){ virgl_renderer_context_create_fence(10+i,0,32+k,1+k); usleep(fe*1000); } }
    if(r||r2)bad++; else virgl_renderer_resource_unref(100+i);
    virgl_renderer_context_destroy(10+i); usleep(gap*1000); }
  printf("%d contexts, %d FAILED, %d lost their finish channel, mean %.2f ms, worst %.1f ms\n",n,bad,lost,sum/(n-1),worst); return 0; }
