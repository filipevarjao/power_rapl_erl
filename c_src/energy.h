/* energy.h -- interface shared by the platform energy readers.           */
/*                                                                         */
/* Every reader fills an array of counters and returns NULL on success,   */
/* or the name of an Erlang atom that says why it failed ("eacces", ...). */
/* Readers never call exit() and never abort the BEAM.                     */

#ifndef POWER_RAPL_ERL_ENERGY_H
#define POWER_RAPL_ERL_ENERGY_H

#define ENERGY_MAX_COUNTERS 64

struct energy_counter {
  const char *domain; /* static string: "package", "core", "dram", ...    */
  int socket;         /* CPU package (socket) number, 0 on one-socket hosts */
  double joules;      /* counter value in joules                           */
  double range;       /* value at which the counter wraps to 0; 0 = never  */
};

/* Linux perf_event "power" PMU. Needs perf_event_paranoid <= 0 or        */
/* CAP_PERFMON. Counters start at 0 when first opened and never wrap.     */
const char *energy_perf_read(struct energy_counter *out, int max, int *n);

/* Linux /dev/cpu/N/msr, Intel and AMD. Needs root or CAP_SYS_RAWIO.      */
const char *energy_msr_read(struct energy_counter *out, int max, int *n);

/* macOS IOReport "Energy Model" (Apple Silicon). No root needed.         */
/* Counters start at 0 when first read and never wrap.                    */
const char *energy_ioreport_read(struct energy_counter *out, int max, int *n);

void energy_linux_init(void);
void energy_linux_shutdown(void);
void energy_darwin_init(void);
void energy_darwin_shutdown(void);

#endif
