/* rapl_erl.c -- Erlang NIF entry points for the native energy readers.   */
/* by Filipe Varjão -- varjaofilipe @ gmail.com                          */
/*                                                                         */
/* Each NIF returns                                                        */
/*   {ok, [{Domain :: atom(), Socket :: integer(),                         */
/*          Joules :: float(), WrapAroundJoules :: float()}]}              */
/* or {error, Reason :: atom()}. A WrapAroundJoules of 0.0 means the      */
/* counter never wraps.                                                    */

#include "erl_nif.h"
#include "energy.h"

typedef const char *(*reader_fn)(struct energy_counter *, int, int *);

static ERL_NIF_TERM atom_ok;
static ERL_NIF_TERM atom_error;

static ERL_NIF_TERM run_reader(ErlNifEnv *env, reader_fn reader)
{
  struct energy_counter c[ENERGY_MAX_COUNTERS];
  ERL_NIF_TERM list;
  const char *err;
  int n = 0, i;

  err = reader(c, ENERGY_MAX_COUNTERS, &n);
  if (err)
    return enif_make_tuple2(env, atom_error, enif_make_atom(env, err));

  list = enif_make_list(env, 0);
  for (i = n - 1; i >= 0; i--) {
    ERL_NIF_TERM t = enif_make_tuple4(env,
                                      enif_make_atom(env, c[i].domain),
                                      enif_make_int(env, c[i].socket),
                                      enif_make_double(env, c[i].joules),
                                      enif_make_double(env, c[i].range));
    list = enif_make_list_cell(env, t, list);
  }
  return enif_make_tuple2(env, atom_ok, list);
}

static ERL_NIF_TERM perf_read(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
  (void)argc; (void)argv;
  return run_reader(env, energy_perf_read);
}

static ERL_NIF_TERM msr_read(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
  (void)argc; (void)argv;
  return run_reader(env, energy_msr_read);
}

static ERL_NIF_TERM ioreport_read(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
  (void)argc; (void)argv;
  return run_reader(env, energy_ioreport_read);
}

static int load(ErlNifEnv *env, void **priv_data, ERL_NIF_TERM load_info)
{
  (void)priv_data; (void)load_info;
  atom_ok    = enif_make_atom(env, "ok");
  atom_error = enif_make_atom(env, "error");
  energy_linux_init();
  energy_darwin_init();
  return 0;
}

static int upgrade(ErlNifEnv *env, void **priv_data, void **old_priv_data,
                   ERL_NIF_TERM load_info)
{
  (void)old_priv_data;
  return load(env, priv_data, load_info);
}

static void unload(ErlNifEnv *env, void *priv_data)
{
  (void)env; (void)priv_data;
  energy_linux_shutdown();
  energy_darwin_shutdown();
}

/* IOReport sampling talks to the kernel through IOKit and can take a    */
/* while, so it runs on a dirty I/O scheduler. The others are syscalls   */
/* of a few microseconds.                                                 */
static ErlNifFunc nif_funcs[] = {
  {"perf_read",     0, perf_read,     0},
  {"msr_read",      0, msr_read,      0},
  {"ioreport_read", 0, ioreport_read, ERL_NIF_DIRTY_JOB_IO_BOUND},
};

ERL_NIF_INIT(rapl_nif, nif_funcs, load, NULL, upgrade, unload)
