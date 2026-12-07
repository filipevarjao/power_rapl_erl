### Energy Profiling for Erlang and Elixir

`power_rapl_erl` measures the energy a piece of Erlang or Elixir code uses,
and splits it across the functions it ran. It reads the CPU's own energy
counters: RAPL on Intel and AMD under Linux, IOReport on Apple Silicon.

### Requirements

- Erlang/OTP 27 or newer (tested on OTP 29.1.2) and rebar3 3.24 or newer.
- A C compiler and `make`.
- One of:

| Platform                 | Source     | Needs                                              |
|--------------------------|------------|----------------------------------------------------|
| Linux, Intel or AMD      | `powercap` | read access to `energy_uj`: run the setup script once |
| Linux, Intel or AMD      | `perf`     | `kernel.perf_event_paranoid` <= 0, or `CAP_PERFMON` |
| Linux, Intel or AMD      | `msr`      | root or `CAP_SYS_RAWIO`, and `modprobe msr`        |
| macOS, Apple Silicon     | `ioreport` | nothing                                            |

Sources are tried top to bottom and the first one that works is used.
Intel Macs, virtual machines and most containers expose no energy counters:
you get an error that says so, never a crash.

### Run without root on Linux

Linux makes the energy counters root-only, because fine-grained energy
readings can leak data from other processes (CVE-2020-8694, "Platypus").
Rather than running the BEAM as root, grant a group read access once:

    $ sudo scripts/linux-grant-energy-access.sh     # creates group "power", adds you
    $ newgrp power                                  # or log out and back in

It installs a udev rule, so the permission comes back after every reboot.
`--remove` undoes it. Only add users you trust to the group.

`/dev/cpu/*/msr` cannot be opened up the same way: the kernel checks
`CAP_SYS_RAWIO` whatever the file's mode, and giving that to `beam.smp`
would hand the whole VM raw hardware access. powercap reads the same RAPL
registers through the kernel, so it is the one to open up.

### Build

    $ rebar3 compile
    $ rebar3 shell

or, without rebar3:

    $ make
    $ make shell        # same as: erl -pa ebin

### Measure one call

    1> power_rapl_erl:measure(fibonacci, fib, [30]).
    {ok,#{result => 832040, time_us => 21854, source => powercap,
          domains => #{package => 0.41, core => 0.33, uncore => 0.0,
                       dram => 0.02, psys => 0.66},
          energy_joules => 0.41}}

The counters are read once before and once after the whole call, so every
recursive call, every clause and every helper it runs, and every process
it spawns and waits for, is counted exactly once. If the call raises, the
reading is kept and the exception is returned as `raised => {Class, Reason}`.

`energy_joules` is the CPU package on x86 and the sum of CPU, GPU, ANE and
DRAM on Apple Silicon. `domains` breaks it down.

Options (`measure/4`):

- `#{repeat => N}`: run the call N times and also report `per_call_joules`.
  The counters tick about once per millisecond, so calls shorter than that
  need repeating.
- `#{baseline => true}`: also measure the machine idling for as long, and
  report `net_joules`. The counters cover the whole chip, idle power and
  other programs included.

### Energy per function

    2> power_rapl_erl:profile(fibonacci, fib, [25]).
    Result: 75025
    Source: powercap, total: 0.052114 J in 2113 us

    FUNCTION                                   CALLS    SHARE     ENERGY (J)
    fibonacci:fib/1                           242785   91.40%       0.047632
    ...

Sampling the counters at every function entry and exit cannot work: they
tick once per millisecond, and nested or recursive calls would count the
same joules many times. So the call runs twice: once untraced to measure the
real energy, and once under BEAM `call_time` tracing, which counts every
call of every function (whatever clause matched, however deep the
recursion) and the time spent in each one excluding its callees. Each
function gets the energy in proportion to that time. The result is an
estimate, and the call must be safe to run twice.

`energy_profile:profile/4` returns the numbers instead of printing them.
Options: `modules` (`all` or a list to trace), `top`, plus those of
`measure/4`.

### Measure any stretch of time

    {ok, S0} = power_rapl_erl:sample(),
    ... anything, across processes ...
    {ok, S1} = energy_source:sample(maps:get(source, S0)),
    energy_source:diff(S0, S1).     %% #{package => J, ...}

### Configuration

    {power_rapl_erl, [{sources, [perf, powercap]}]}

sets which sources are tried and in which order. Any module exporting
`read/0 -> {ok, [{Domain, Socket, Joules, WrapAroundJoules}]} | {error, Reason}`
can be listed too, for example a reader for an external power meter.

### Elixir

    iex> :power_rapl_erl.measure(Fibonacci, :fib, [30])
    iex> :power_rapl_erl.profile(Fibonacci, :fib, [25])
