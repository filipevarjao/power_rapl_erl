-module(rapl_erl_SUITE).
-include_lib("common_test/include/ct.hrl").

-compile(export_all).

all() -> [start_energy_profiling_test/1].

init_per_testcase(_, Config) ->
    io:format("CONFIG ~p~n", [Config]),
    compile:file("support/fibonacci"),
    A = fibonacci:fib(4),
    io:format("result ~p~n", [A]).

end_per_testcase(_, _Config) ->
	ok.

start_energy_profiling_test(_) ->
    io:format("HELLOMOTO", []),
    ok.