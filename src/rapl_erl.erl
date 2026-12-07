-module(rapl_erl).
-moduledoc """
Measures the energy consumed while running a function.

The energy counters are sampled once before and once after the whole call,
so every recursive call, clause and helper it runs, and every process it
spawns and waits for, is included exactly once. For a breakdown per
function see `profile/4`.

The counters measure the whole machine (the CPU package on x86, the SoC on
Apple Silicon), not one process: other work running at the same time is
counted too, as is the idle power of the chip. Use the `baseline` option
to subtract the idle part.
""".

-export([start_energy_profiling/3, start/3,
         measure/3, measure/4,
         profile/3, profile/4,
         print_h/0, print_r/4]).

-doc """
Runs `apply(M, F, A)` in a new process and prints the energy it consumed.
""".
-spec start_energy_profiling(module(), atom(), [term()]) -> pid().
start_energy_profiling(M, F, A) ->
    spawn(fun() -> start(M, F, A) end).

-doc "Runs `apply(M, F, A)` in the calling process and prints the energy table.".
-spec start(module(), atom(), [term()]) -> ok | {error, term()}.
start(M, F, A) ->
    case measure(M, F, A) of
        {ok, #{source := Source, domains := Domains,
               energy_joules := Er, time_us := Time} = R} ->
            print_outcome(R),
            io:format("Source: ~p, time: ~b us~n", [Source, Time]),
            print_h(),
            print_r(M, F, fmt(Er), domains(Domains));
        {error, Reason} = Error ->
            print_error(Reason),
            Error
    end.

-doc "Same as `measure(M, F, A, #{})`.".
-spec measure(module(), atom(), [term()]) -> {ok, map()} | {error, term()}.
measure(M, F, A) ->
    measure(M, F, A, #{}).

-doc """
Runs `apply(M, F, A)` between two energy samples and returns

    #{result => Result,            % only when the call returned
      raised => {Class, Reason},   % only when the call raised
      time_us => Microseconds,
      source => powercap | perf | msr | ioreport,
      domains => #{package => J, core => J, dram => J, ...},
      energy_joules => J}          % headline figure, see energy_source:total/1

An exception does not lose the reading: it is reported under `raised`.

Options:

- `repeat` (default 1): run the call N times between the samples and add
  `per_call_joules` and `per_call_us`. The counters tick about once per
  millisecond, so calls shorter than that need repeating to read anything
  but noise.
- `baseline` (default `false`): also measure the machine idling for the
  same time and add `baseline_joules` and `net_joules`
  (`energy_joules - baseline_joules`, never below 0).
""".
-spec measure(module(), atom(), [term()], map()) -> {ok, map()} | {error, term()}.
measure(M, F, A, Opts) ->
    Repeat = maps:get(repeat, Opts, 1),
    true = is_integer(Repeat) andalso Repeat >= 1,
    maybe
        {ok, #{source := Source} = Before} ?= energy_source:sample(),
        T0 = erlang:monotonic_time(microsecond),
        Outcome = run(M, F, A, Repeat),
        T1 = erlang:monotonic_time(microsecond),
        {ok, After} ?= energy_source:sample(Source),
        Domains = energy_source:diff(Before, After),
        Joules = energy_source:total(Domains),
        Time = T1 - T0,
        R0 = Outcome#{time_us => Time, source => Source,
                      domains => Domains, energy_joules => Joules},
        R1 = case Repeat of
                 1 -> R0;
                 _ -> R0#{repeat => Repeat,
                          per_call_joules => Joules / Repeat,
                          per_call_us => Time / Repeat}
             end,
        baseline(R1, maps:get(baseline, Opts, false))
    end.

%% Only the last result is kept when repeating.
run(M, F, A, 1) ->
    try #{result => apply(M, F, A)}
    catch Class:Reason -> #{raised => {Class, Reason}}
    end;
run(M, F, A, N) ->
    try
        _ = apply(M, F, A),
        run(M, F, A, N - 1)
    catch Class:Reason -> #{raised => {Class, Reason}}
    end.

baseline(R, false) ->
    {ok, R};
baseline(#{source := Source, time_us := Time, energy_joules := Joules} = R, true) ->
    maybe
        {ok, Before} ?= energy_source:sample(Source),
        timer:sleep(max(1, Time div 1000)),
        {ok, After} ?= energy_source:sample(Source),
        Idle = energy_source:total(energy_source:diff(Before, After)),
        {ok, R#{baseline_joules => Idle, net_joules => max(0.0, Joules - Idle)}}
    end.

-doc "Same as `profile(M, F, A, #{})`.".
-spec profile(module(), atom(), [term()]) -> ok | {error, term()}.
profile(M, F, A) ->
    profile(M, F, A, #{}).

-doc """
Prints the energy of `apply(M, F, A)` split per function, recursion
included. Takes the options of `measure/4` and `energy_profile:profile/4`;
`top` defaults to 20 here. Use `energy_profile:profile/4` for the numbers.
""".
-spec profile(module(), atom(), [term()], map()) -> ok | {error, term()}.
profile(M, F, A, Opts) ->
    case energy_profile:profile(M, F, A, maps:merge(#{top => 20}, Opts)) of
        {ok, #{source := Source, energy_joules := J, time_us := T,
               functions := Functions} = R} ->
            print_outcome(R),
            io:format("Source: ~p, total: ~.6f J in ~b us~n~n", [Source, J, T]),
            io:format("~-50s ~10s ~8s ~14s~n", ["FUNCTION", "CALLS", "SHARE", "ENERGY (J)"]),
            [io:format("~-50s ~10b ~7.2f% ~14.6f~n",
                       [mfa(MFA), Calls, Share * 100, Fj])
             || #{mfa := MFA, calls := Calls, share := Share, joules := Fj} <- Functions],
            ok;
        {error, Reason} = Error ->
            print_error(Reason),
            Error
    end.

mfa({M, F, A}) -> io_lib:format("~s:~s/~b", [M, F, A]).

print_outcome(#{result := Result}) -> io:format("Result: ~p~n", [Result]);
print_outcome(#{raised := {Class, Reason}}) ->
    io:format("Raised: ~p:~p~n", [Class, Reason]).

print_error(Reason) ->
    io:format("power_rapl_erl: cannot read the energy counters: ~p~n"
              "power_rapl_erl: ~s~n",
              [Reason, energy_source:hint(Reason)]).

domains(Domains) ->
    lists:join(" ", [io_lib:format("~s=~.6f", [D, J])
                     || {D, J} <- lists:sort(maps:to_list(Domains))]).

fmt(Float) ->
    io_lib:format("~.6f", [Float]).

-doc false.
print_h() ->
    io:format(format(), ["MODULE", "FUNCTION", "ENERGY (J)", "DOMAINS (J)"]).

-doc false.
print_r(M, F, Energy, Domains) ->
    io:format(format(), [M, F, Energy, Domains]).

format() ->
    "~12s |~12s |~14s | ~s~n".
