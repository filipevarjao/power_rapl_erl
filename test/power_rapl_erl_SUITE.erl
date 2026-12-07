-module(power_rapl_erl_SUITE).
-include_lib("common_test/include/ct.hrl").

-compile(export_all).

all() -> [hello_world_test/1].

hello_world_test(_) ->
    io:format("HELLOMOTO", []),
    ok.