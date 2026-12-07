-module(fibonacci).
-export([fib/1, start/1]).
-import(rapl_erl, [start_energy_profiling/1]).

start(Number) ->
    rapl_erl:start_energy_profiling(fibonacci, fib, [Number]).

fib(0) -> 0;
fib(1) -> 1;
fib(N) -> fib(N - 1) + fib(N - 2).