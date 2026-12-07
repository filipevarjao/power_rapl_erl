-module(energy_tests).
-include_lib("eunit/include/eunit.hrl").

%% ---------------------------------------------------------------------
%% energy_powercap, against a fake sysfs tree
%% ---------------------------------------------------------------------

fake_tree(Zones) ->
    Root = filename:join(os:getenv("TMPDIR", "/tmp"),
                         "powercap_" ++ integer_to_list(erlang:unique_integer([positive]))),
    [begin
         Dir = filename:join(Root, Zone),
         ok = filelib:ensure_path(Dir),
         [ok = file:write_file(filename:join(Dir, F), V ++ "\n") || {F, V} <- Files]
     end || {Zone, Files} <- Zones],
    %% The control-type directory and the MMIO duplicate must be ignored.
    ok = filelib:ensure_path(filename:join(Root, "intel-rapl")),
    ok = filelib:ensure_path(filename:join(Root, "intel-rapl-mmio:0")),
    Root.

zone(Name, Uj) -> zone(Name, Uj, "262143328850").
zone(Name, Uj, Max) ->
    [{"name", Name}, {"energy_uj", Uj}, {"max_energy_range_uj", Max}].

powercap_two_sockets_test() ->
    Root = fake_tree([{"intel-rapl:0", zone("package-0", "1000000")},
                      {"intel-rapl:0:0", zone("core", "500000")},
                      {"intel-rapl:1", zone("package-1", "2000000")},
                      {"intel-rapl:1:0", zone("dram", "250000")}]),
    {ok, Counters} = energy_powercap:read(Root),
    ?assertEqual([{package, 0, 1.0}, {core, 0, 0.5},
                  {package, 1, 2.0}, {dram, 1, 0.25}],
                 [{D, S, J} || {D, S, J, _} <- Counters]).

powercap_psys_test() ->
    Root = fake_tree([{"intel-rapl:0", zone("package-0", "1")},
                      {"intel-rapl:1", zone("psys", "2")}]),
    {ok, Counters} = energy_powercap:read(Root),
    ?assertMatch([{package, 0, _, _}, {psys, 0, _, _}], Counters).

powercap_skips_unreadable_zones_test() ->
    Root = fake_tree([{"intel-rapl:0", zone("package-0", "1000000")},
                      {"intel-rapl:0:2", [{"name", "dram"}]}]),
    ?assertMatch({ok, [{package, 0, 1.0, _}]}, energy_powercap:read(Root)).

powercap_no_zones_test() ->
    Root = fake_tree([]),
    ?assertEqual({error, enoent}, energy_powercap:read(Root)).

powercap_missing_root_test() ->
    ?assertEqual({error, enoent}, energy_powercap:read("/nonexistent/powercap")).

%% ---------------------------------------------------------------------
%% energy_source:diff/2 and total/1
%% ---------------------------------------------------------------------

s(Counters) -> #{source => powercap, counters => Counters}.

diff_sums_sockets_test() ->
    B = s([{package, 0, 10.0, 100.0}, {package, 1, 20.0, 100.0}, {dram, 0, 1.0, 100.0}]),
    A = s([{package, 0, 13.0, 100.0}, {package, 1, 24.0, 100.0}, {dram, 0, 1.5, 100.0}]),
    ?assertEqual(#{package => 7.0, dram => 0.5}, energy_source:diff(B, A)).

diff_wraparound_test() ->
    B = s([{package, 0, 98.0, 100.0}]),
    A = s([{package, 0, 3.0, 100.0}]),
    ?assertEqual(#{package => 5.0}, energy_source:diff(B, A)).

diff_never_wrapping_counter_test() ->
    %% Range 0.0 means the counter never wraps: a decrease is not energy.
    B = s([{cpu, 0, 5.0, 0.0}]),
    A = s([{cpu, 0, 4.0, 0.0}]),
    ?assertEqual(#{cpu => 0.0}, energy_source:diff(B, A)).

diff_same_domain_and_socket_twice_test() ->
    %% Two dies of one package: matched by position, not overwritten.
    B = s([{package, 0, 1.0, 100.0}, {package, 0, 10.0, 100.0}]),
    A = s([{package, 0, 2.0, 100.0}, {package, 0, 12.0, 100.0}]),
    ?assertEqual(#{package => 3.0}, energy_source:diff(B, A)).

diff_ignores_counters_missing_from_one_sample_test() ->
    B = s([{package, 0, 1.0, 100.0}]),
    A = s([{package, 0, 2.0, 100.0}, {core, 0, 9.0, 100.0}]),
    ?assertEqual(#{package => 1.0}, energy_source:diff(B, A)).

total_test_() ->
    [?_assertEqual(2.0, energy_source:total(#{package => 2.0, core => 1.0, psys => 9.0})),
     ?_assertEqual(9.0, energy_source:total(#{psys => 9.0, core => 1.0})),
     ?_assertEqual(3.0, energy_source:total(#{cpu => 1.0, gpu => 1.5, ane => 0.5})),
     ?_assertEqual(0.0, energy_source:total(#{}))].

%% ---------------------------------------------------------------------
%% Source selection
%% ---------------------------------------------------------------------

with_sources(Sources, Fun) ->
    application:load(power_rapl_erl),
    application:set_env(power_rapl_erl, sources, Sources),
    try Fun()
    after application:unset_env(power_rapl_erl, sources)
    end.

unknown_sources_report_every_failure_test() ->
    with_sources([nope, other],
                 fun() ->
                         ?assertEqual({error, {no_energy_source,
                                               [{nope, unknown_source},
                                                {other, unknown_source}]}},
                                      energy_source:sample())
                 end).

no_sources_test() ->
    with_sources([], fun() ->
                             ?assertEqual({error, unsupported_platform},
                                          energy_source:sample())
                     end).

%% On real hardware: either a reading, or a clear error per source.
%% Never a crash.
real_hardware_test() ->
    case rapl_erl:measure(lists, seq, [1, 100000]) of
        {ok, #{energy_joules := J, domains := D, source := Src}} ->
            ?debugFmt("~p: ~.6f J ~p", [Src, J, D]),
            ?assert(J >= 0.0);
        {error, {no_energy_source, Errors}} ->
            ?debugFmt("no energy source: ~p", [Errors]),
            ?assert(lists:all(fun({S, R}) -> is_atom(S) andalso is_atom(R) end, Errors));
        {error, unsupported_platform} ->
            ok
    end.

nif_sources_return_tagged_tuples_test_() ->
    [?_assertMatch({T, _} when T =:= ok; T =:= error, rapl_nif:Fun())
     || Fun <- [perf_read, msr_read, ioreport_read]].

%% ---------------------------------------------------------------------
%% measure/4 and energy_profile, against a fake source
%% ---------------------------------------------------------------------

fake(Fun) -> with_sources([fake_energy_source], Fun).

%% Number of fib/1 calls for fib(N), over all three clauses.
fib_calls(0) -> 1;
fib_calls(1) -> 1;
fib_calls(N) -> 1 + fib_calls(N - 1) + fib_calls(N - 2).

measure_reports_domains_test() ->
    fake(fun() ->
                 {ok, R} = rapl_erl:measure(timer, sleep, [5]),
                 #{source := fake_energy_source, result := ok,
                   energy_joules := J, domains := #{core := C}} = R,
                 ?assert(J >= 5.0),
                 ?assert(abs(C - J / 2) < 0.01)
         end).

measure_keeps_reading_when_call_raises_test() ->
    fake(fun() ->
                 {ok, R} = rapl_erl:measure(fib_sample, boom, []),
                 ?assertMatch(#{raised := {error, boom}, energy_joules := _}, R),
                 ?assertNot(maps:is_key(result, R))
         end).

measure_repeat_test() ->
    fake(fun() ->
                 {ok, R} = rapl_erl:measure(timer, sleep, [2], #{repeat => 3}),
                 #{repeat := 3, per_call_joules := P, energy_joules := J} = R,
                 ?assert(abs(P * 3 - J) < 1.0e-9),
                 ?assert(J >= 6.0)
         end).

measure_baseline_test() ->
    fake(fun() ->
                 {ok, R} = rapl_erl:measure(timer, sleep, [5], #{baseline => true}),
                 ?assertMatch(#{baseline_joules := _, net_joules := _}, R),
                 #{net_joules := N} = R,
                 ?assert(N >= 0.0)
         end).

profile_counts_every_clause_and_recursion_test() ->
    fake(fun() ->
                 {ok, R} = energy_profile:profile(fib_sample, fib, [15],
                                                  #{modules => [fib_sample, lists]}),
                 #{functions := Fs, energy_joules := J} = R,
                 ByMfa = maps:from_list([{MFA, F} || #{mfa := MFA} = F <- Fs]),
                 #{calls := FibCalls} = maps:get({fib_sample, fib, 1}, ByMfa),
                 ?assertEqual(fib_calls(15), FibCalls),
                 #{calls := HelperCalls} = maps:get({fib_sample, helper, 1}, ByMfa),
                 ?assertEqual(fib_calls(15) div 2, HelperCalls),
                 %% Shares add up to 1 and the joules to the measured total:
                 %% nested and recursive calls are not counted twice.
                 ?assert(abs(lists:sum([S || #{share := S} <- Fs]) - 1.0) < 1.0e-9),
                 ?assert(abs(lists:sum([Fj || #{joules := Fj} <- Fs]) - J) < 1.0e-6),
                 %% Heaviest first.
                 Shares = [S || #{share := S} <- Fs],
                 ?assertEqual(lists:reverse(lists:sort(Shares)), Shares)
         end).

profile_all_modules_test() ->
    fake(fun() ->
                 {ok, #{functions := Fs}} =
                     energy_profile:profile(fib_sample, fib, [12], #{top => 5}),
                 ?assert(length(Fs) =< 5),
                 ?assert(lists:any(fun(#{mfa := {M, _, _}}) -> M =:= fib_sample end, Fs)),
                 ?assertNot(lists:any(fun(#{mfa := {M, _, _}}) -> M =:= energy_profile end, Fs))
         end).

profile_survives_raising_call_test() ->
    fake(fun() ->
                 ?assertMatch({ok, #{raised := {error, boom}, functions := _}},
                              energy_profile:profile(fib_sample, boom, [],
                                                     #{modules => [fib_sample]}))
         end).
