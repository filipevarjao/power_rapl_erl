-module(energy_powercap).
-moduledoc """
Reads RAPL energy counters from the Linux powercap sysfs tree
(`/sys/class/powercap/intel-rapl:*`), in pure Erlang.

The `intel-rapl` driver serves Intel CPUs and, since Linux 5.11, AMD Zen
CPUs too. Every zone is read: one `package` per socket, plus `core`,
`uncore`, `dram` and `psys` where the CPU has them.

Since Linux 5.10 `energy_uj` is readable only by root. Run
`scripts/linux-grant-energy-access.sh` once to let a group read it.
""".

-export([read/0, read/1]).

-define(ROOT, "/sys/class/powercap").

-doc "Same as `read(\"/sys/class/powercap\")`.".
-spec read() -> {ok, [energy_source:counter()]} | {error, atom()}.
read() ->
    read(?ROOT).

-doc "Reads every `intel-rapl:*` zone below `Root`.".
-spec read(file:filename()) -> {ok, [energy_source:counter()]} | {error, atom()}.
read(Root) ->
    case file:list_dir(Root) of
        {ok, Names} ->
            Zones = lists:sort([N || N <- Names, lists:prefix("intel-rapl:", N)]),
            collect([read_zone(Root, Z) || Z <- Zones]);
        {error, _} = Error ->
            Error
    end.

%% Keeps every zone that could be read. When none could, reports the most
%% useful error: a permission problem beats "not found".
collect(Results) ->
    case [C || {ok, C} <- Results] of
        [] ->
            Errors = [R || {error, R} <- Results],
            {error, pick_error(Errors)};
        Counters ->
            {ok, Counters}
    end.

pick_error([]) -> enoent;
pick_error(Errors) ->
    case [E || E <- Errors, E =:= eacces orelse E =:= eperm] of
        [E | _] -> E;
        [] -> hd(Errors)
    end.

read_zone(Root, Zone) ->
    Dir = filename:join(Root, Zone),
    maybe
        {ok, Name} ?= read_string(filename:join(Dir, "name")),
        {ok, Uj} ?= read_integer(filename:join(Dir, "energy_uj")),
        Range = case read_integer(filename:join(Dir, "max_energy_range_uj")) of
                    {ok, R} -> R / 1.0e6;
                    {error, _} -> 0.0
                end,
        {Domain, Socket} = domain(Name, parent_socket(Root, Zone)),
        {ok, {Domain, Socket, Uj / 1.0e6, Range}}
    end.

%% "intel-rapl:0:1" is a child of "intel-rapl:0", whose name says the socket.
parent_socket(Root, Zone) ->
    case string:split(Zone, ":", all) of
        [_, Top, _Sub] ->
            Parent = filename:join([Root, "intel-rapl:" ++ Top, "name"]),
            case read_string(Parent) of
                {ok, Name} -> element(2, domain(Name, 0));
                {error, _} -> 0
            end;
        _ ->
            0
    end.

%% "package-0", or "package-0-die-1" on multi-die CPUs.
domain("package-" ++ N, Socket) ->
    case string:to_integer(N) of
        {P, _} when is_integer(P) -> {package, P};
        _ -> {package, Socket}
    end;
domain("psys", _) -> {psys, 0};
domain("core", Socket) -> {core, Socket};
domain("uncore", Socket) -> {uncore, Socket};
domain("dram", Socket) -> {dram, Socket};
domain(Other, Socket) -> {list_to_atom(Other), Socket}.

read_string(Path) ->
    case file:read_file(Path) of
        {ok, Bin} -> {ok, string:trim(binary_to_list(Bin))};
        {error, _} = Error -> Error
    end.

read_integer(Path) ->
    maybe
        {ok, S} ?= read_string(Path),
        try {ok, list_to_integer(S)}
        catch error:badarg -> {error, bad_value}
        end
    end.
