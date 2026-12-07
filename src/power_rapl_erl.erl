-module(power_rapl_erl).
-moduledoc """
Energy profiling for Erlang and Elixir.

Reads the CPU energy counters of Linux (Intel and AMD RAPL) and macOS
(Apple Silicon). See `energy_source` for what each platform needs.
""".

-export([measure/3, measure/4, profile/3, profile/4, sample/0]).

-doc "Same as `rapl_erl:measure/3`: the energy of one call.".
-spec measure(module(), atom(), [term()]) -> {ok, map()} | {error, term()}.
measure(M, F, A) ->
    rapl_erl:measure(M, F, A).

-doc "Same as `rapl_erl:measure/4`.".
-spec measure(module(), atom(), [term()], map()) -> {ok, map()} | {error, term()}.
measure(M, F, A, Opts) ->
    rapl_erl:measure(M, F, A, Opts).

-doc "Same as `rapl_erl:profile/3`: prints the energy split per function.".
-spec profile(module(), atom(), [term()]) -> ok | {error, term()}.
profile(M, F, A) ->
    rapl_erl:profile(M, F, A).

-doc "Same as `rapl_erl:profile/4`.".
-spec profile(module(), atom(), [term()], map()) -> ok | {error, term()}.
profile(M, F, A, Opts) ->
    rapl_erl:profile(M, F, A, Opts).

-doc """
Reads the raw counters once. Take two samples and pass them to
`energy_source:diff/2` to measure any stretch of time, not just one call.
""".
-spec sample() -> {ok, energy_source:sample()} | {error, term()}.
sample() ->
    energy_source:sample().
