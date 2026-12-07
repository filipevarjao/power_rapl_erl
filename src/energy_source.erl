-module(energy_source).
-moduledoc """
Picks an energy source for the running OS and turns two samples into
joules per domain.

Sources, tried in this order unless the `sources` application
environment variable says otherwise:

| OS    | Source     | Needs                                              |
|-------|------------|----------------------------------------------------|
| Linux | `powercap` | read access to `energy_uj` (see `scripts/`)        |
| Linux | `perf`     | `perf_event_paranoid` <= 0 or `CAP_PERFMON`        |
| Linux | `msr`      | root or `CAP_SYS_RAWIO`, `modprobe msr`            |
| macOS | `ioreport` | nothing: Apple Silicon only                        |

Any other module that exports `read/0` returning
`{ok, [counter()]} | {error, atom()}` can be listed in `sources` too.

Domains are `package`, `core`, `uncore`, `dram` and `psys` on x86, and
`cpu`, `gpu`, `ane` and `dram` on Apple Silicon.
""".

-export([sources/0, sample/0, sample/1, diff/2, total/1, hint/1]).

-export_type([source/0, counter/0, sample/0]).

-type source() :: powercap | perf | msr | ioreport | module().
-type counter() :: {Domain :: atom(), Socket :: non_neg_integer(),
                    Joules :: float(), WrapAroundJoules :: float()}.
-type sample() :: #{source := source(), counters := [counter()]}.

-doc "The sources tried on this OS, in order.".
-spec sources() -> [source()].
sources() ->
    case application:get_env(power_rapl_erl, sources) of
        {ok, Sources} when is_list(Sources) -> Sources;
        _ -> default_sources(os:type())
    end.

default_sources({unix, linux}) -> [powercap, perf, msr];
default_sources({unix, darwin}) -> [ioreport];
default_sources(_) -> [].

-doc """
Reads the first source that works. On failure returns why each source
failed, for example `{error, {no_energy_source, [{powercap, eacces},
{perf, eacces}, {msr, eacces}]}}`.
""".
-spec sample() -> {ok, sample()} | {error, unsupported_platform}
                | {error, {no_energy_source, [{source(), atom()}]}}.
sample() ->
    case sources() of
        [] -> {error, unsupported_platform};
        Sources -> first(Sources, [])
    end.

first([], Errors) ->
    {error, {no_energy_source, lists:reverse(Errors)}};
first([Source | Rest], Errors) ->
    case sample(Source) of
        {ok, _} = Ok -> Ok;
        {error, Reason} -> first(Rest, [{Source, Reason} | Errors])
    end.

-doc "Reads one given source.".
-spec sample(source()) -> {ok, sample()} | {error, atom()}.
sample(Source) ->
    case read(Source) of
        {ok, Counters} -> {ok, #{source => Source, counters => Counters}};
        {error, _} = Error -> Error
    end.

read(powercap) -> energy_powercap:read();
read(perf) -> nif(fun rapl_nif:perf_read/0);
read(msr) -> nif(fun rapl_nif:msr_read/0);
read(ioreport) -> nif(fun rapl_nif:ioreport_read/0);
read(Mod) when is_atom(Mod) ->
    %% A custom source: any module exporting read/0 with the same contract,
    %% for example a reader for an external power meter.
    _ = code:ensure_loaded(Mod),
    case erlang:function_exported(Mod, read, 0) of
        true -> Mod:read();
        false -> {error, unknown_source}
    end;
read(_) -> {error, unknown_source}.

%% The powercap source works without the NIF; the others need it.
nif(Fun) ->
    try Fun()
    catch error:undef -> {error, nif_not_loaded};
          error:nif_library_not_loaded -> {error, nif_not_loaded}
    end.

-doc """
Joules used per domain between two samples of the same source, summed over
sockets. Handles counters that wrapped around between the samples.
""".
-spec diff(sample(), sample()) -> #{atom() => float()}.
diff(#{counters := Before}, #{counters := After}) ->
    B = keyed(Before),
    lists:foldl(
      fun({Key = {Domain, _, _}, {Ja, Range}}, Acc) ->
              case B of
                  #{Key := {Jb, _}} ->
                      maps:update_with(Domain, fun(V) -> V + delta(Jb, Ja, Range) end,
                                       delta(Jb, Ja, Range), Acc);
                  #{} ->
                      Acc
              end
      end, #{}, maps:to_list(keyed(After))).

%% Counters are matched by {Domain, Socket, Nth}: Nth tells apart two
%% counters that share a domain and socket (one per die, for example).
keyed(Counters) ->
    {Map, _} = lists:foldl(
                 fun({D, S, J, R}, {M, Seen}) ->
                         N = maps:get({D, S}, Seen, 0),
                         {M#{{D, S, N} => {J, R}}, Seen#{{D, S} => N + 1}}
                 end, {#{}, #{}}, Counters),
    Map.

delta(Jb, Ja, _Range) when Ja >= Jb -> Ja - Jb;
delta(Jb, Ja, Range) when Range > 0 -> Range - Jb + Ja;
delta(_Jb, _Ja, _Range) -> 0.0.

-doc """
The headline figure for a `diff/2` result: `package` when the CPU reports
it, else `psys`, else the sum of every domain (Apple Silicon reports
`cpu`, `gpu` and so on, but no package).
""".
-spec total(#{atom() => float()}) -> float().
total(#{package := J}) -> J;
total(#{psys := J}) -> J;
total(Domains) -> lists:sum([0.0 | maps:values(Domains)]).

-doc "A one-line suggestion for a `sample/0` error.".
-spec hint(term()) -> string().
hint({no_energy_source, Errors}) ->
    Denied = [S || {S, R} <- Errors, R =:= eacces orelse R =:= eperm],
    case {os:type(), Denied} of
        {{unix, linux}, [_ | _]} ->
            "the energy counters need root. Run "
            "scripts/linux-grant-energy-access.sh once (sudo) to let "
            "your user read them, then log in again.";
        {{unix, darwin}, _} ->
            "this Mac exposes no IOReport energy channels "
            "(Intel Macs do not; Apple Silicon does).";
        _ ->
            "no RAPL counters found: is this a virtual machine?"
    end;
hint(unsupported_platform) ->
    "energy counters are supported on Linux and macOS only.";
hint(_) ->
    "".
