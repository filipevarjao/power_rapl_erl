/* energy_darwin.c -- macOS energy reader using IOReport "Energy Model".  */
/*                                                                         */
/* IOReport is the private framework behind `powermetrics`; unlike        */
/* powermetrics it can be read by an ordinary user. On Apple Silicon it   */
/* reports CPU, GPU, ANE and DRAM energy. Intel Macs expose no energy     */
/* channels, so the reader returns no_energy_channels there.               */
/*                                                                         */
/* IOReport hands out deltas between two samples. This file keeps one    */
/* subscription and adds every delta to running totals, so Erlang sees    */
/* monotonic counters starting at 0, like every other source.             */

#include "energy.h"

#ifdef __APPLE__

#include <CoreFoundation/CoreFoundation.h>
#include <pthread.h>
#include <stdint.h>
#include <string.h>

typedef struct IOReportSubscription *IOReportSubscriptionRef;

extern CFDictionaryRef IOReportCopyChannelsInGroup(CFStringRef group,
                                                   CFStringRef subgroup,
                                                   uint64_t a, uint64_t b,
                                                   uint64_t c);
extern IOReportSubscriptionRef IOReportCreateSubscription(
    void *a, CFMutableDictionaryRef channels,
    CFMutableDictionaryRef *subscribed, uint64_t channel_id, CFTypeRef b);
extern CFDictionaryRef IOReportCreateSamples(IOReportSubscriptionRef sub,
                                             CFMutableDictionaryRef channels,
                                             CFTypeRef a);
extern CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef prev,
                                                  CFDictionaryRef cur,
                                                  CFTypeRef a);
extern int64_t IOReportSimpleGetIntegerValue(CFDictionaryRef item, int32_t idx);
extern CFStringRef IOReportChannelGetChannelName(CFDictionaryRef item);
extern CFStringRef IOReportChannelGetUnitLabel(CFDictionaryRef item);

enum { D_CPU, D_GPU, D_ANE, D_DRAM, N_DOMAINS };
static const char *domain_names[N_DOMAINS] = {"cpu", "gpu", "ane", "dram"};

static struct {
  pthread_mutex_t lock;
  int ready;
  IOReportSubscriptionRef sub;
  CFMutableDictionaryRef channels;
  CFDictionaryRef prev;
  int seen[N_DOMAINS];
  double total[N_DOMAINS];
} ior = { PTHREAD_MUTEX_INITIALIZER, 0, NULL, NULL, NULL, {0}, {0} };

static int ends_with(const char *s, const char *suffix)
{
  size_t ls = strlen(s), lx = strlen(suffix);
  return ls >= lx && strcmp(s + ls - lx, suffix) == 0;
}

/* Only whole-unit channels: per-core and per-cluster channels would be */
/* counted twice.                                                        */
static int channel_domain(const char *name)
{
  if (ends_with(name, "CPU Energy")) return D_CPU;  /* also DIE_n_CPU Energy */
  if (ends_with(name, "GPU Energy")) return D_GPU;
  if (strncmp(name, "ANE", 3) == 0) return D_ANE;
  if (strncmp(name, "DRAM", 4) == 0) return D_DRAM;
  return -1;
}

static double unit_scale(const char *unit)
{
  if (strcmp(unit, "mJ") == 0) return 1e-3;
  if (strcmp(unit, "uJ") == 0 || strcmp(unit, "\xc2\xb5J") == 0) return 1e-6;
  if (strcmp(unit, "nJ") == 0) return 1e-9;
  return 0.0;
}

static void cfstr(CFStringRef s, char *buf, size_t size)
{
  buf[0] = '\0';
  if (s) CFStringGetCString(s, buf, (CFIndex)size, kCFStringEncodingUTF8);
}

/* Adds the delta between two samples to the totals. */
static void accumulate(CFDictionaryRef delta)
{
  CFArrayRef items;
  CFIndex i, count;

  items = (CFArrayRef)CFDictionaryGetValue(delta, CFSTR("IOReportChannels"));
  if (!items) return;
  count = CFArrayGetCount(items);
  for (i = 0; i < count; i++) {
    CFDictionaryRef item = (CFDictionaryRef)CFArrayGetValueAtIndex(items, i);
    char name[128], unit[16];
    double scale;
    int d;

    cfstr(IOReportChannelGetChannelName(item), name, sizeof name);
    if ((d = channel_domain(name)) < 0) continue;
    cfstr(IOReportChannelGetUnitLabel(item), unit, sizeof unit);
    if ((scale = unit_scale(unit)) == 0.0) continue;
    ior.seen[d] = 1;
    ior.total[d] += (double)IOReportSimpleGetIntegerValue(item, 0) * scale;
  }
}

static const char *ioreport_open(void)
{
  CFDictionaryRef group;
  CFMutableDictionaryRef subscribed = NULL;

  group = IOReportCopyChannelsInGroup(CFSTR("Energy Model"), NULL, 0, 0, 0);
  if (!group) return "no_energy_channels";
  ior.channels = CFDictionaryCreateMutableCopy(kCFAllocatorDefault,
                                               CFDictionaryGetCount(group),
                                               group);
  CFRelease(group);
  if (!ior.channels) return "read_failed";

  ior.sub = IOReportCreateSubscription(NULL, ior.channels, &subscribed, 0, NULL);
  if (subscribed) CFRelease(subscribed);
  if (!ior.sub) {
    CFRelease(ior.channels);
    ior.channels = NULL;
    return "no_energy_channels";
  }

  ior.prev = IOReportCreateSamples(ior.sub, ior.channels, NULL);
  if (!ior.prev) return "read_failed";
  /* A zero-length delta tells us which channels exist on this Mac. */
  {
    CFDictionaryRef delta = IOReportCreateSamplesDelta(ior.prev, ior.prev, NULL);
    if (delta) { accumulate(delta); CFRelease(delta); }
  }
  ior.ready = 1;
  return NULL;
}

const char *energy_ioreport_read(struct energy_counter *out, int max, int *n)
{
  const char *err = NULL;
  int d;

  *n = 0;
  pthread_mutex_lock(&ior.lock);
  if (!ior.ready) err = ioreport_open();
  if (!err) {
    CFDictionaryRef cur = IOReportCreateSamples(ior.sub, ior.channels, NULL);

    if (cur) {
      CFDictionaryRef delta = IOReportCreateSamplesDelta(ior.prev, cur, NULL);
      if (delta) { accumulate(delta); CFRelease(delta); }
      CFRelease(ior.prev);
      ior.prev = cur;
    }
    for (d = 0; d < N_DOMAINS && *n < max; d++) {
      if (!ior.seen[d]) continue;
      out[*n].domain = domain_names[d];
      out[*n].socket = 0;
      out[*n].joules = ior.total[d];
      out[*n].range  = 0.0;
      (*n)++;
    }
    if (*n == 0) err = "no_energy_channels";
  }
  pthread_mutex_unlock(&ior.lock);
  return err;
}

void energy_darwin_init(void) { }

void energy_darwin_shutdown(void)
{
  pthread_mutex_lock(&ior.lock);
  if (ior.prev) CFRelease(ior.prev);
  if (ior.channels) CFRelease(ior.channels);
  /* The subscription has no documented release call; it lives as long  */
  /* as the process.                                                     */
  ior.prev = NULL;
  ior.channels = NULL;
  ior.sub = NULL;
  ior.ready = 0;
  pthread_mutex_unlock(&ior.lock);
}

#else /* !__APPLE__ */

const char *energy_ioreport_read(struct energy_counter *out, int max, int *n)
{
  (void)out; (void)max;
  *n = 0;
  return "unsupported_platform";
}

void energy_darwin_init(void) { }
void energy_darwin_shutdown(void) { }

#endif
