-module(energy_profile).
-moduledoc """
Splits the energy of a call across the functions it ran.

Sampling the energy counter at every function entry and exit does not
work: the counters tick about once per millisecond, nested and recursive
calls would count the same joules many times, and a function with several
clauses or deep recursion would be entered thousands of times.

Instead the call runs twice:

1. untraced, between two energy samples (`rapl_erl:measure/4`): this gives
   the real energy and time;
2. under `call_time` tracing: the BEAM counts every call of every function,
   whatever clause matched and however deep the recursion, and the time
   spent in each one *excluding* the functions it called.

Each function then gets the energy in proportion to its own time. The
shares are estimates: tracing adds a cost per call, so functions making
many tiny calls look a little heavier than they are, and the call runs
twice, so it should not have side effects that matter.
""".

-export([profile/4, call_times/4]).

-doc """
Measures `apply(M, F, A)` and adds a `functions` list to the
`rapl_erl:measure/4` result, heaviest first:

    #{mfa => {M, F, Arity}, calls => N, time_us => OwnTime,
      share => 0.0..1.0, joules => Joules}

Options, besides those of `rapl_erl:measure/4`:

- `modules`: `all` (default) or a list of modules to trace. Time spent in
  untraced modules is credited to the traced function that called them.
- `top`: keep only the N heaviest functions (default: all).
""".
-spec profile(module(), atom(), [term()], map()) -> {ok, map()} | {error, term()}.
profile(M, F, A, Opts) ->
    maybe
        {ok, #{energy_joules := Joules} = Measured} ?= rapl_erl:measure(M, F, A, Opts),
        Repeat = maps:get(repeat, Opts, 1),
        Times = call_times(M, F, A, Opts#{repeat => Repeat}),
        Total = lists:sum([0 | [Us || {_, _, Us} <- Times]]),
        Functions = [#{mfa => MFA, calls => Calls, time_us => Us,
                       share => share(Us, Total),
                       joules => Joules * share(Us, Total)}
                     || {MFA, Calls, Us} <- Times],
        {ok, Measured#{functions => top(Functions, maps:get(top, Opts, all))}}
    end.

share(_Us, 0) -> 0.0;
share(Us, Total) -> Us / Total.

top(Functions, all) -> Functions;
top(Functions, N) when is_integer(N), N >= 0 -> lists:sublist(Functions, N).

-doc """
Runs `apply(M, F, A)` under `call_time` tracing in a new process and
returns `[{MFA, Calls, OwnTimeUs}]`, heaviest first. Processes the call
spawns are traced too.
""".
-spec call_times(module(), atom(), [term()], map()) ->
          [{mfa(), non_neg_integer(), non_neg_integer()}].
call_times(M, F, A, Opts) ->
    Modules = maps:get(modules, Opts, all),
    Repeat = maps:get(repeat, Opts, 1),
    _ = code:ensure_loaded(M),
    [code:ensure_loaded(Mod) || is_list(Modules), Mod <- Modules],
    Session = trace:session_create(?MODULE, self(), []),
    try
        set_patterns(Session, Modules),
        {Pid, Ref} = spawn_monitor(fun() -> worker(M, F, A, Repeat) end),
        _ = trace:process(Session, Pid, true, [call, set_on_spawn]),
        Pid ! go,
        receive {'DOWN', Ref, process, Pid, _} -> ok end,
        %% Stop counting before reading, so the reads are not timed.
        _ = trace:process(Session, all, false, [call]),
        collect(Session, traced_modules(Modules))
    after
        trace:session_destroy(Session)
    end.

worker(M, F, A, Repeat) ->
    receive go -> ok end,
    try repeat(M, F, A, Repeat)
    catch _:_ -> ok
    end.

repeat(_M, _F, _A, 0) -> ok;
repeat(M, F, A, N) -> _ = apply(M, F, A), repeat(M, F, A, N - 1).

set_patterns(Session, all) ->
    _ = trace:function(Session, {'_', '_', '_'}, true, [call_time, local]),
    %% Modules the call loads while it runs.
    _ = trace:function(Session, on_load, true, [call_time, local]),
    ok;
set_patterns(Session, Modules) ->
    [trace:function(Session, {Mod, '_', '_'}, true, [call_time, local])
     || Mod <- Modules],
    ok.

traced_modules(all) -> [Mod || {Mod, _} <- code:all_loaded(), Mod =/= ?MODULE];
traced_modules(Modules) -> Modules.

collect(Session, Modules) ->
    Rows = [{{Mod, Fun, Arity}, Calls, Us}
            || Mod <- Modules,
               {Fun, Arity} <- functions(Mod),
               {Calls, Us} <- [call_time(Session, {Mod, Fun, Arity})],
               Calls > 0],
    lists:reverse(lists:keysort(3, Rows)).

functions(Mod) ->
    try Mod:module_info(functions)
    catch _:_ -> []
    end.

%% Sums the per-process counts of every process that ran the function.
call_time(Session, MFA) ->
    case trace:info(Session, MFA, call_time) of
        {call_time, PerPid} when is_list(PerPid) ->
            lists:foldl(fun({_Pid, C, S, Us}, {Ca, Ua}) ->
                                {Ca + C, Ua + S * 1000000 + Us}
                        end, {0, 0}, PerPid);
        _ ->
            {0, 0}
    end.
