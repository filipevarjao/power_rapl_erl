-module(rapl_nif).
-moduledoc """
Native energy readers (priv/power_rapl_erl.so).

Every function returns `{ok, [energy_source:counter()]}` or
`{error, Reason}`. Use `energy_source` instead of calling these directly.
""".

-export([perf_read/0, msr_read/0, ioreport_read/0]).

-on_load(init/0).

-nifs([perf_read/0, msr_read/0, ioreport_read/0]).

-define(APP, power_rapl_erl).
-define(LIB, "power_rapl_erl").

init() ->
    erlang:load_nif(filename:join(priv_dir(), ?LIB), 0).

-doc """
Linux perf_event `power` PMU. Needs `kernel.perf_event_paranoid` <= 0 or
`CAP_PERFMON`.
""".
-spec perf_read() -> {ok, [energy_source:counter()]} | {error, atom()}.
perf_read() ->
    erlang:nif_error(nif_library_not_loaded).

-doc "Linux `/dev/cpu/N/msr`, Intel and AMD. Needs root or `CAP_SYS_RAWIO`.".
-spec msr_read() -> {ok, [energy_source:counter()]} | {error, atom()}.
msr_read() ->
    erlang:nif_error(nif_library_not_loaded).

-doc "macOS IOReport energy channels (Apple Silicon). No root needed.".
-spec ioreport_read() -> {ok, [energy_source:counter()]} | {error, atom()}.
ioreport_read() ->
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
