/* energy_linux.c -- Linux energy readers: perf_event power PMU and MSR.  */
/*                                                                         */
/* The powercap sysfs source is read in Erlang (energy_powercap.erl), so  */
/* it works even when this NIF cannot be loaded.                           */
/*                                                                         */
/* MSR code based on rapl-read.c by Vince Weaver                           */
/* http://web.eece.maine.edu/~vweaver/projects/rapl/rapl-read.c            */

#include "energy.h"

#ifdef __linux__

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <unistd.h>
#include <linux/perf_event.h>

#if defined(__x86_64__) || defined(__i386__)
#include <cpuid.h>
#define HAVE_X86 1
#endif

#define MAX_SOCKETS 64

static const char *errno_reason(int err)
{
  switch (err) {
    case ENOENT: return "enoent";
    case EACCES: return "eacces";
    case EPERM:  return "eperm";
    case ENXIO:  return "no_cpu";
    case EIO:    return "not_supported";
    case ENODEV: return "not_supported";
    case EINVAL: return "not_supported";
    default:     return "read_failed";
  }
}

/* Permission errors are the ones worth reporting over "not found". */
static int worse(int a, int b)
{
  if (a == EACCES || a == EPERM) return a;
  if (b == EACCES || b == EPERM) return b;
  return a ? a : b;
}

static int read_file(const char *path, char *buf, size_t size)
{
  ssize_t n;
  int fd = open(path, O_RDONLY);

  if (fd < 0) return errno;
  n = read(fd, buf, size - 1);
  close(fd);
  if (n <= 0) return EIO;
  buf[n] = '\0';
  return 0;
}

static int cpu_socket(int cpu)
{
  char path[128], buf[32];

  snprintf(path, sizeof path,
           "/sys/devices/system/cpu/cpu%d/topology/physical_package_id", cpu);
  if (read_file(path, buf, sizeof buf) != 0) return 0;
  return atoi(buf);
}

/* ---------------------------------------------------------------------- */
/* perf_event power PMU                                                    */
/* ---------------------------------------------------------------------- */

#define PERF_DIR "/sys/bus/event_source/devices/power"

static const struct { const char *event; const char *domain; } perf_events[] = {
  {"energy-pkg",   "package"},
  {"energy-cores", "core"},
  {"energy-gpu",   "uncore"},
  {"energy-ram",   "dram"},
  {"energy-psys",  "psys"},
};
#define N_PERF_EVENTS (sizeof perf_events / sizeof perf_events[0])

struct perf_counter {
  int fd;
  int socket;
  const char *domain;
  double scale;
};

static struct {
  pthread_mutex_t lock;
  int opened;
  int n;
  struct perf_counter c[ENERGY_MAX_COUNTERS];
} perf = { PTHREAD_MUTEX_INITIALIZER, 0, 0, {{0, 0, NULL, 0.0}} };

/* Parses a cpu list such as "0", "0,18" or "0-3" into cpus[]. */
static int parse_cpulist(const char *s, int *cpus, int max)
{
  int n = 0;

  while (*s && n < max) {
    char *end;
    long a = strtol(s, &end, 10), b;

    if (end == s) break;
    b = a;
    s = end;
    if (*s == '-') {
      b = strtol(s + 1, &end, 10);
      s = end;
    }
    for (; a <= b && n < max; a++) cpus[n++] = (int)a;
    if (*s == ',') s++;
    else break;
  }
  return n;
}

static long perf_event_open(struct perf_event_attr *attr, pid_t pid, int cpu,
                            int group_fd, unsigned long flags)
{
  return syscall(__NR_perf_event_open, attr, pid, cpu, group_fd, flags);
}

static void perf_close_all(void)
{
  int i;

  for (i = 0; i < perf.n; i++) close(perf.c[i].fd);
  perf.n = 0;
  perf.opened = 0;
}

/* Opens one counter per (event, socket). Called with perf.lock held. */
static int perf_open_all(void)
{
  char buf[256], path[256];
  int cpus[MAX_SOCKETS], ncpus, type, err = ENOENT;
  size_t e;
  int i;

  if ((err = read_file(PERF_DIR "/type", buf, sizeof buf)) != 0) return err;
  type = atoi(buf);
  if (read_file(PERF_DIR "/cpumask", buf, sizeof buf) != 0) strcpy(buf, "0");
  ncpus = parse_cpulist(buf, cpus, MAX_SOCKETS);
  err = ENOENT;

  for (e = 0; e < N_PERF_EVENTS; e++) {
    unsigned int config;
    double scale;

    snprintf(path, sizeof path, PERF_DIR "/events/%s", perf_events[e].event);
    if (read_file(path, buf, sizeof buf) != 0) continue; /* not on this CPU */
    if (sscanf(buf, "event=%x", &config) != 1) continue;
    snprintf(path, sizeof path, PERF_DIR "/events/%s.scale", perf_events[e].event);
    if (read_file(path, buf, sizeof buf) != 0) continue;
    scale = strtod(buf, NULL);

    for (i = 0; i < ncpus && perf.n < ENERGY_MAX_COUNTERS; i++) {
      struct perf_event_attr attr;
      long fd;

      memset(&attr, 0, sizeof attr);
      attr.type = (unsigned int)type;
      attr.size = sizeof attr;
      attr.config = config;
      fd = perf_event_open(&attr, -1, cpus[i], -1, 0);
      if (fd < 0) {
        err = worse(errno, err);
        continue;
      }
      perf.c[perf.n].fd = (int)fd;
      perf.c[perf.n].socket = cpu_socket(cpus[i]);
      perf.c[perf.n].domain = perf_events[e].domain;
      perf.c[perf.n].scale = scale;
      perf.n++;
    }
  }

  if (perf.n == 0) return err;
  perf.opened = 1;
  return 0;
}

const char *energy_perf_read(struct energy_counter *out, int max, int *n)
{
  int i, err = 0;

  *n = 0;
  pthread_mutex_lock(&perf.lock);
  if (!perf.opened) err = perf_open_all();
  for (i = 0; !err && i < perf.n && *n < max; i++) {
    uint64_t count;

    if (read(perf.c[i].fd, &count, sizeof count) != (ssize_t)sizeof count)
      continue;
    out[*n].domain = perf.c[i].domain;
    out[*n].socket = perf.c[i].socket;
    out[*n].joules = (double)count * perf.c[i].scale;
    out[*n].range  = 0.0; /* 64-bit count kept by the kernel: never wraps */
    (*n)++;
  }
  pthread_mutex_unlock(&perf.lock);

  if (err) return errno_reason(err);
  return *n ? NULL : "read_failed";
}

/* ---------------------------------------------------------------------- */
/* MSR                                                                     */
/* ---------------------------------------------------------------------- */

#define MSR_RAPL_POWER_UNIT      0x606
#define MSR_PKG_ENERGY_STATUS    0x611
#define MSR_PP0_ENERGY_STATUS    0x639
#define MSR_PP1_ENERGY_STATUS    0x641
#define MSR_PLATFORM_ENERGY      0x64D

#define MSR_AMD_RAPL_POWER_UNIT  0xC0010299
#define MSR_AMD_PKG_ENERGY       0xC001029B

/* Lowest-numbered online CPU of each socket. */
static int package_cpus(int *cpus, int *sockets, int max)
{
  DIR *dir = opendir("/sys/devices/system/cpu");
  struct dirent *d;
  int n = 0, i;

  if (!dir) return 0;
  while ((d = readdir(dir)) != NULL) {
    int cpu, socket;
    char extra;

    if (sscanf(d->d_name, "cpu%d%c", &cpu, &extra) != 1) continue;
    socket = cpu_socket(cpu);
    for (i = 0; i < n && sockets[i] != socket; i++) ;
    if (i < n) {
      if (cpu < cpus[i]) cpus[i] = cpu;
    } else if (n < max) {
      cpus[n] = cpu;
      sockets[n] = socket;
      n++;
    }
  }
  closedir(dir);
  return n;
}

static int is_amd(void)
{
#ifdef HAVE_X86
  unsigned int a, b, c, d;
  char vendor[13];

  if (!__get_cpuid(0, &a, &b, &c, &d)) return 0;
  memcpy(vendor, &b, 4);
  memcpy(vendor + 4, &d, 4);
  memcpy(vendor + 8, &c, 4);
  vendor[12] = '\0';
  return strcmp(vendor, "AuthenticAMD") == 0 || strcmp(vendor, "HygonGenuine") == 0;
#else
  return 0;
#endif
}

static int rdmsr(int fd, uint32_t which, uint64_t *out)
{
  ssize_t n = pread(fd, out, sizeof *out, (off_t)which);

  if (n == (ssize_t)sizeof *out) return 0;
  return n < 0 ? errno : EIO;
}

static void add_counter(struct energy_counter *out, int max, int *n,
                        const char *domain, int socket, uint64_t raw,
                        double unit)
{
  if (*n >= max) return;
  out[*n].domain = domain;
  out[*n].socket = socket;
  /* RAPL energy status registers are 32 bits wide and wrap around. */
  out[*n].joules = (double)(raw & 0xFFFFFFFFu) * unit;
  out[*n].range  = 4294967296.0 * unit;
  (*n)++;
}

const char *energy_msr_read(struct energy_counter *out, int max, int *n)
{
#ifdef HAVE_X86
  int cpus[MAX_SOCKETS], sockets[MAX_SOCKETS];
  int nsock = package_cpus(cpus, sockets, MAX_SOCKETS);
  int amd = is_amd(), err = ENOENT, s;

  *n = 0;
  if (nsock == 0) { cpus[0] = 0; sockets[0] = 0; nsock = 1; }

  for (s = 0; s < nsock; s++) {
    char path[64];
    uint64_t units, raw;
    double unit;
    int fd, e;

    snprintf(path, sizeof path, "/dev/cpu/%d/msr", cpus[s]);
    if ((fd = open(path, O_RDONLY)) < 0) { err = worse(errno, err); continue; }

    e = rdmsr(fd, amd ? MSR_AMD_RAPL_POWER_UNIT : MSR_RAPL_POWER_UNIT, &units);
    if (!e) e = rdmsr(fd, amd ? MSR_AMD_PKG_ENERGY : MSR_PKG_ENERGY_STATUS, &raw);
    if (e) { close(fd); err = worse(e, err); continue; }

    unit = pow(0.5, (double)((units >> 8) & 0x1f));
    add_counter(out, max, n, "package", sockets[s], raw, unit);
    if (!amd) {
      /* Optional domains: not every Intel CPU has them. */
      if (rdmsr(fd, MSR_PP0_ENERGY_STATUS, &raw) == 0)
        add_counter(out, max, n, "core", sockets[s], raw, unit);
      if (rdmsr(fd, MSR_PP1_ENERGY_STATUS, &raw) == 0)
        add_counter(out, max, n, "uncore", sockets[s], raw, unit);
      if (s == 0 && rdmsr(fd, MSR_PLATFORM_ENERGY, &raw) == 0 && raw != 0)
        add_counter(out, max, n, "psys", 0, raw, unit);
    }
    close(fd);
  }

  return *n ? NULL : errno_reason(err);
#else
  (void)out; (void)max;
  *n = 0;
  return "not_supported";
#endif
}

void energy_linux_init(void) { }

void energy_linux_shutdown(void)
{
  pthread_mutex_lock(&perf.lock);
  perf_close_all();
  pthread_mutex_unlock(&perf.lock);
}

#else /* !__linux__ */

const char *energy_perf_read(struct energy_counter *out, int max, int *n)
{
  (void)out; (void)max;
  *n = 0;
  return "unsupported_platform";
}

const char *energy_msr_read(struct energy_counter *out, int max, int *n)
{
  (void)out; (void)max;
  *n = 0;
  return "unsupported_platform";
}

void energy_linux_init(void) { }
void energy_linux_shutdown(void) { }

#endif
