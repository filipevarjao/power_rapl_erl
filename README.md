### Energy Profiling for Erlang and Elixir

`power_rapl_erl` measures the energy consumed by the whole CPU package while an
Erlang or Elixir function runs. It reads Intel's RAPL (Running Average Power
Limit) counters through a NIF.

### Requirements

- Erlang/OTP 27 or newer (tested against OTP 29.1.2).
- A C compiler and `make`.
- **Linux** on an Intel CPU (or a recent AMD CPU through powercap) to get readings.
  On macOS the project builds and loads, but `rapl_nif:read_rapl/0` returns
  `{error, unsupported_platform}` because macOS has no RAPL interface for
  user programs.

### Build

With [rebar3](https://rebar3.org):

    $ rebar3 compile
    $ rebar3 shell

Without rebar3, using only `erl`, `erlc` and `make`:

    $ make
    $ make shell        # same as: erl -pa ebin

Both build the NIF into `priv/power_rapl_erl.so` and the modules into `ebin`
(or `_build/` with rebar3).

### Access to the energy counters (Linux)

The NIF tries two sources, in this order:

1. **powercap** – `/sys/class/powercap/intel-rapl:0/energy_uj`. Available on
   most modern kernels. Since Linux 5.10 the file is readable only by root; to
   allow your user to read it:

       $ sudo chmod o+r /sys/class/powercap/intel-rapl:0/energy_uj

2. **MSR** – `/dev/cpu/0/msr`. Needs the `msr` module and root
   (or `CAP_SYS_RAWIO`):

       $ sudo modprobe msr
       $ ls /dev/cpu/0/msr

If neither can be read, you get `{error, eacces}`, `{error, enoent}` and so on,
instead of a crash.

### Usage

Erlang:

    1> rapl_erl:start_energy_profiling(fibonacci, fib, [4]).
    Result: 3
        MODULE  |    FUNCTION   |    ENERGY BEFORE      |     ENERGY AFTER      |     ENERGY CONSUMED
     fibonacci  |         fib   |     50267.433258      |     50267.451721      |            0.018463

    2> rapl_erl:measure(fibonacci, fib, [25]).
    {ok,#{result => 75025,time_us => 2113,energy_before => 50268.1,
          energy_after => 50268.13,energy_joules => 0.03}}

Elixir:

    iex(1)> :rapl_erl.start_energy_profiling(Fibonacci, :fib, [4])

`measure/3` returns the numbers instead of printing them. RAPL counters update
about once per millisecond, so very short calls can report `0.0` joules.
