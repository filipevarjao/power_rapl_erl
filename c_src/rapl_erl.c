/* rapl_erl.c -- Erlang NIF that reads the CPU package energy counter     */
/* by Filipe Varjão -- varjaofilipe @ gmail.com                          */
/*                                                                       */
/* Energy is read from Intel RAPL (Running Average Power Limit).        */
/* Two Linux sources are tried, in this order:                           */
/*   1. powercap sysfs: /sys/class/powercap/intel-rapl:0/energy_uj       */
/*      (works on Intel and recent AMD CPUs, no msr module needed)       */
/*   2. MSR device:     /dev/cpu/0/msr  (needs `modprobe msr` + root)   */
/*                                                                       */
/* MSR code based on rapl-read.c by Vince Weaver                         */
/* http://web.eece.maine.edu/~vweaver/projects/rapl/rapl-read.c          */
/*                                                                       */
/* The NIF never calls exit(): every failure is returned to Erlang as    */
/* {error, Reason} so a missing counter cannot take down the BEAM.       */

#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "erl_nif.h"

#define MSR_RAPL_POWER_UNIT   0x606
#define MSR_PKG_ENERGY_STATUS 0x611

#define POWERCAP_DIR "/sys/class/powercap/intel-rapl:0"

static ERL_NIF_TERM atom_ok;
static ERL_NIF_TERM atom_error;

static ERL_NIF_TERM make_error(ErlNifEnv *env, const char *reason)
{
  return enif_make_tuple2(env, atom_error, enif_make_atom(env, reason));
}

static const char *errno_reason(int err)
{
  switch (err) {
    case ENOENT: return "enoent";
    case EACCES: return "eacces";
    case EPERM:  return "eperm";
    case ENXIO:  return "no_cpu";
    case EIO:    return "msr_not_supported";
    default:     return "read_failed";
  }
}

#ifdef __linux__

/* Reads one unsigned integer from a sysfs file. Returns 0 or an errno. */
static int read_sysfs_u64(const char *path, uint64_t *out)
{
  char buf[64];
  ssize_t n;
  int fd = open(path, O_RDONLY);

  if (fd < 0) return errno;
  n = read(fd, buf, sizeof buf - 1);
  close(fd);
  if (n <= 0) return EIO;
  buf[n] = '\0';
  *out = strtoull(buf, NULL, 10);
  return 0;
}

static int read_powercap(double *joules, double *range)
{
  uint64_t energy_uj, max_uj;
  int err = read_sysfs_u64(POWERCAP_DIR "/energy_uj", &energy_uj);

  if (err) return err;
  if (read_sysfs_u64(POWERCAP_DIR "/max_energy_range_uj", &max_uj) != 0)
    max_uj = 0;
  *joules = (double)energy_uj / 1e6;
  *range  = (double)max_uj / 1e6;
  return 0;
}

static int read_msr(int fd, off_t which, uint64_t *out)
{
  if (pread(fd, out, sizeof *out, which) != (ssize_t)sizeof *out)
    return errno ? errno : EIO;
  return 0;
}

static int read_msr_energy(double *joules, double *range)
{
  uint64_t units, status;
  double energy_units;
  int err;
  int fd = open("/dev/cpu/0/msr", O_RDONLY);

  if (fd < 0) return errno;
  err = read_msr(fd, MSR_RAPL_POWER_UNIT, &units);
  if (!err) err = read_msr(fd, MSR_PKG_ENERGY_STATUS, &status);
  close(fd);
  if (err) return err;

  energy_units = pow(0.5, (double)((units >> 8) & 0x1f));
  /* The package energy counter is 32 bits wide and wraps around. */
  *joules = (double)(status & 0xFFFFFFFFu) * energy_units;
  *range  = 4294967296.0 * energy_units;
  return 0;
}

#endif /* __linux__ */

/* read_rapl() -> {ok, Joules, WrapAroundJoules} | {error, Reason} */
static ERL_NIF_TERM read_rapl(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
#ifdef __linux__
  double joules = 0.0, range = 0.0;
  int err_powercap, err_msr;

  (void)argc; (void)argv;

  err_powercap = read_powercap(&joules, &range);
  if (err_powercap == 0)
    return enif_make_tuple3(env, atom_ok,
                            enif_make_double(env, joules),
                            enif_make_double(env, range));

  err_msr = read_msr_energy(&joules, &range);
  if (err_msr == 0)
    return enif_make_tuple3(env, atom_ok,
                            enif_make_double(env, joules),
                            enif_make_double(env, range));

  /* Report the most useful reason: a permission problem beats "not found". */
  if (err_powercap == EACCES || err_powercap == EPERM)
    return make_error(env, errno_reason(err_powercap));
  return make_error(env, errno_reason(err_msr));
#else
  (void)argc; (void)argv;
  (void)errno_reason;
  return make_error(env, "unsupported_platform");
#endif
}

static int load(ErlNifEnv *env, void **priv_data, ERL_NIF_TERM load_info)
{
  (void)priv_data; (void)load_info;
  atom_ok    = enif_make_atom(env, "ok");
  atom_error = enif_make_atom(env, "error");
  return 0;
}

static int upgrade(ErlNifEnv *env, void **priv_data, void **old_priv_data,
                   ERL_NIF_TERM load_info)
{
  (void)old_priv_data;
  return load(env, priv_data, load_info);
}

static ErlNifFunc nif_funcs[] = {
  {"read_rapl", 0, read_rapl, 0}
};

ERL_NIF_INIT(rapl_nif, nif_funcs, load, NULL, upgrade, NULL)
