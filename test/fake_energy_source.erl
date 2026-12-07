-module(fake_energy_source).
-moduledoc "Test energy source: 1 J per millisecond of wall time, one package.".
-export([read/0]).

read() ->
    Ms = erlang:monotonic_time(microsecond) / 1000,
    {ok, [{package, 0, Ms, 0.0}, {core, 0, Ms / 2, 0.0}]}.
