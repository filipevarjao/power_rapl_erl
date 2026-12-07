-module(rapl_erl).
-moduledoc "Measures the CPU energy consumed while running a function.".

-export([start_energy_profiling/3, start/3, measure/3,
         print_h/0, print_r/5]).

-doc """
Runs `apply(M, F, A)` in a new process and prints the energy it consumed.
""".
-spec start_energy_profiling(module(), atom(), [term()]) -> pid().
start_energy_profiling(M, F, A) ->
    spawn(fun() -> start(M, F, A) end).

-doc "Runs `apply(M, F, A)` in the calling process and prints the energy table.".
-spec start(module(), atom(), [term()]) -> ok | {error, atom()}.
start(M, F, A) ->
    case measure(M, F, A) of
        {ok, #{result := Result, energy_before := Eb,
               energy_after := Ea, energy_joules := Er}} ->
            io:format("Result: ~p~n", [Result]),
            print_h(),
            print_r(M, F, fmt(Eb), fmt(Ea), fmt(Er));
        {error, Reason} = Error ->
            io:format("power_rapl_erl: cannot read RAPL energy counter: ~p~n",
                      [Reason]),
            Error
    end.

-doc """
Runs `apply(M, F, A)` and returns its result with the energy used, in joules,
and the time taken, in microseconds.

RAPL counters update roughly every millisecond, so very short calls can show
0.0 J.
""".
-spec measure(module(), atom(), [term()]) ->
          {ok, #{result := term(), time_us := non_neg_integer(),
                 energy_before := float(), energy_after := float(),
                 energy_joules := float()}}
          | {error, atom()}.
measure(M, F, A) ->
    case rapl_nif:read_rapl() of
        {ok, Eb, Range} ->
            {Time, Result} = timer:tc(M, F, A),
            case rapl_nif:read_rapl() of
                {ok, Ea, _} ->
                    {ok, #{result => Result,
                           time_us => Time,
                           energy_before => Eb,
                           energy_after => Ea,
                           energy_joules => consumed(Eb, Ea, Range)}};
                {error, _} = Error ->
                    Error
            end;
        {error, _} = Error ->
            Error
    end.

%% The hardware counter wraps around to zero once it reaches Range.
consumed(Eb, Ea, _Range) when Ea >= Eb -> Ea - Eb;
consumed(Eb, Ea, Range) when Range > 0 -> Range - Eb + Ea;
consumed(_Eb, _Ea, _Range) -> 0.0.

fmt(Float) ->
    io_lib:format("~.6f", [Float]).

-doc false.
print_h() ->
    H = ["MODULE", "FUNCTION", "ENERGY BEFORE", "ENERGY AFTER", "ENERGY CONSUMED"],
    io:format(format(), H).

-doc false.
print_r(M, F, Eb, Ea, Er) ->
    io:format(format(), [M, F, Eb, Ea, Er]).

format() ->
    "~10s\t|~12s\t|~17s\t|~17s\t|~20s\r\n".
