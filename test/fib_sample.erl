-module(fib_sample).
-moduledoc "Recursion with several clauses and a helper, for the profiler tests.".
-export([fib/1, boom/0]).

fib(0) -> 0;
fib(1) -> 1;
fib(N) when N > 1 -> fib(N - 1) + fib(N - 2) + helper(N).

helper(N) -> lists:sum(lists:seq(1, N rem 7)) * 0.

boom() -> error(boom).
