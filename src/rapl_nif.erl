-module(rapl_nif).
-moduledoc "Thin wrapper around the RAPL NIF (priv/power_rapl_erl.so).".

-export([read_rapl/0]).

-on_load(init/0).

-nifs([read_rapl/0]).

-define(APP, power_rapl_erl).
-define(LIB, "power_rapl_erl").

init() ->
    erlang:load_nif(filename:join(priv_dir(), ?LIB), 0).

-doc """
Reads the CPU package energy counter.

Returns `{ok, Joules, WrapAroundJoules}`, where `WrapAroundJoules` is the value
at which the hardware counter wraps back to zero, or `{error, Reason}` when
RAPL cannot be read (for example `unsupported_platform` on macOS, or `eacces`
when the counter needs root).
""".
-spec read_rapl() -> {ok, float(), float()} | {error, atom()}.
read_rapl() ->
    erlang:nif_error(nif_library_not_loaded).

priv_dir() ->
    case code:priv_dir(?APP) of
        {error, bad_name} ->
            %% Not loaded as an OTP application (e.g. `erl -pa ebin`):
            %% look for ../priv next to the directory holding this .beam.
            Ebin = filename:dirname(code:which(?MODULE)),
            filename:join(filename:dirname(Ebin), "priv");
        Dir ->
            Dir
    end.
