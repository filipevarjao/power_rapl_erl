-module(power_rapl_erl).
-moduledoc "Energy profiling for Erlang and Elixir using Intel RAPL.".

-export([profile/3, measure/3]).

-doc "Same as `rapl_erl:start_energy_profiling/3`.".
-spec profile(module(), atom(), [term()]) -> pid().
profile(M, F, A) ->
    rapl_erl:start_energy_profiling(M, F, A).

-doc "Same as `rapl_erl:measure/3`.".
-spec measure(module(), atom(), [term()]) ->
          {ok, map()} | {error, atom()}.
measure(M, F, A) ->
    rapl_erl:measure(M, F, A).
