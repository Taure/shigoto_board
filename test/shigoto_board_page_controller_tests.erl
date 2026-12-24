-module(shigoto_board_page_controller_tests).
-include_lib("eunit/include/eunit.hrl").

-define(M, shigoto_board_page_controller).

%% ---------------------------------------------------------------------------
%% pure helpers
%% ---------------------------------------------------------------------------

filters_from_qs_defaults_test() ->
    {ok, F} = ?M:filters_from_qs([]),
    ?assertEqual(~"", maps:get(filter_state, F)),
    ?assertEqual(~"", maps:get(filter_queue, F)),
    ?assertEqual(~"", maps:get(filter_worker, F)),
    ?assertEqual(1, maps:get(page, F)).

filters_from_qs_parses_test() ->
    {ok, F} = ?M:filters_from_qs([
        {~"state", ~"retryable"}, {~"queue", ~"mailers"}, {~"page", ~"3"}
    ]),
    ?assertEqual(~"retryable", maps:get(filter_state, F)),
    ?assertEqual(~"mailers", maps:get(filter_queue, F)),
    ?assertEqual(3, maps:get(page, F)).

filters_from_qs_bad_page_defaults_to_one_test() ->
    ?assertEqual(1, page([{~"page", ~"nope"}])),
    ?assertEqual(1, page([{~"page", ~"0"}])).

filters_from_qs_drops_unusable_values_test() ->
    Long = binary:copy(~"q", 256),
    {ok, F} = ?M:filters_from_qs([
        {~"state", ~"available' OR 1=1"}, {~"queue", Long}, {~"worker", <<255, 254>>}
    ]),
    ?assertEqual(~"", maps:get(filter_state, F)),
    ?assertEqual(~"", maps:get(filter_queue, F)),
    ?assertEqual(~"", maps:get(filter_worker, F)),
    {ok, Kept} = ?M:filters_from_qs([{~"queue", binary:copy(~"q", 255)}]),
    ?assertEqual(binary:copy(~"q", 255), maps:get(filter_queue, Kept)).

filters_from_qs_refuses_control_characters_test() ->
    [
        ?assertEqual(
            {Name, Value, {error, control_character}},
            {Name, Value, ?M:filters_from_qs([{~"page", ~"1"}, {Name, Value}])}
        )
     || Name <- [~"state", ~"queue", ~"worker", ~"page", ~"sort", ~"anything"],
        Value <- [
            ~"\r", ~"\n", ~"a\r\nb", <<"a", 0>>, ~"\t", <<16#1F>>, <<16#7F>>, <<"x", 16#1B, "[0m">>
        ]
    ],
    ?assertEqual({error, control_character}, ?M:filters_from_qs([{~"na\rme", ~"v"}])),
    ?assertEqual({error, control_character}, ?M:filters_from_qs([{~"na\nme", true}])),
    ?assertMatch({ok, _}, ?M:filters_from_qs([{~"queue", ~"a b~\x{20AC}"}, {~"flag", true}])).

a_query_string_that_does_not_parse_is_refused_test() ->
    [
        begin
            ?assertEqual({Qs, error}, {Qs, ?M:request_qs(#{qs => Qs})}),
            ?assertEqual(
                {Qs, {error, malformed_query_string}}, {Qs, ?M:filters_from_request(#{qs => Qs})}
            ),
            ?assertEqual({Qs, {status, 400}}, {Qs, ?M:jobs(#{qs => Qs})})
        end
     || Qs <- [~"queue=%ZZ", ~"queue=%", ~"%4=1", ~"state=available&worker=%G0", ~"page=%2"]
    ],
    ?assertEqual(
        {ok, [{~"queue", ~"a b"}, {~"x", true}]}, ?M:request_qs(#{qs => ~"queue=a%20b&x"})
    ),
    ?assertEqual({ok, []}, ?M:request_qs(#{qs => ~""})).

a_refused_query_string_renders_nothing_test() ->
    ?assertEqual({status, 400}, ?M:jobs(#{qs => ~"queue=a%0Db"})),
    ?assertEqual({status, 400}, ?M:jobs(#{qs => ~"page=1&x=%00"})).

filters_from_qs_refuses_a_page_beyond_the_last_test() ->
    ?assertEqual(400, shigoto_board:max_page()),
    ?assertEqual(400, page([{~"page", ~"400"}])),
    ?assertEqual(1, page([{~"page", ~"-3"}])),
    ?assertEqual(1, page([{~"page", ~"-99999999999999999"}])),
    ?assertEqual(1, page([{~"page", ~"4e2"}])),
    ?assertEqual(1, page([{~"page", true}])),
    [
        ?assertEqual(
            {Page, {error, page_out_of_range}}, {Page, ?M:filters_from_qs([{~"page", Page}])}
        )
     || Page <- [
            ~"401",
            ~"999999",
            ~"99999999999999999999",
            ~"0000000000000000001",
            binary:copy(~"9", 100000),
            binary:copy(~"x", 19)
        ]
    ],
    ?assertEqual({status, 400}, ?M:jobs(#{qs => ~"state=available&page=401"})),
    ?assertEqual(
        {error, control_character}, ?M:filters_from_qs([{~"page", ~"401"}, {~"queue", ~"a\rb"}])
    ),
    application:set_env(shigoto_board, max_page, 3),
    try
        ?assertEqual(3, page([{~"page", ~"3"}])),
        ?assertEqual({error, page_out_of_range}, ?M:filters_from_qs([{~"page", ~"4"}])),
        [
            begin
                application:set_env(shigoto_board, max_page, Invalid),
                ?assertEqual({Invalid, 400}, {Invalid, shigoto_board:max_page()})
            end
         || Invalid <- [0, -1, 100001, infinity, ~"50", 2.5]
        ]
    after
        application:unset_env(shigoto_board, max_page)
    end.

page(Qs) ->
    {ok, #{page := Page}} = ?M:filters_from_qs(Qs),
    Page.

page_atom_maps_known_pages_test() ->
    ?assertEqual(overview, ?M:page_atom(~"overview")),
    ?assertEqual(queues, ?M:page_atom(~"queues")),
    ?assertEqual(jobs, ?M:page_atom(~"jobs")),
    ?assertEqual(failures, ?M:page_atom(~"failures")),
    ?assertEqual(dlq, ?M:page_atom(~"dlq")).

page_atom_unknown_defaults_overview_test() ->
    ?assertEqual(overview, ?M:page_atom(~"bogus")).

%% ---------------------------------------------------------------------------
%% full controller path (dashboard mocked)
%% ---------------------------------------------------------------------------

controller_test_() ->
    {foreach, fun setup/0, fun cleanup/1, [
        fun index_returns_full_page/0,
        fun jobs_uses_qs_filters/0,
        fun a_read_only_request_gets_pages_without_buttons/0,
        fun a_dashboard_error_is_shown_not_empty_tables/0,
        fun dlq_queries_discarded_state/0,
        fun an_invalid_shigoto_setting_is_named_on_the_page/0
    ]}.

setup() ->
    application:set_env(shigoto_board, prefix, ~"/shigoto"),
    stunt:new(shigoto_dashboard, [non_strict]),
    stunt:expect(shigoto_dashboard, job_counts, 0, {ok, #{available => 3}}),
    stunt:expect(shigoto_dashboard, queue_stats, 0, {ok, [#{queue => ~"default", available => 3}]}),
    stunt:expect(shigoto_dashboard, worker_stats, 0, {ok, []}),
    stunt:expect(shigoto_dashboard, stale_jobs, 0, {ok, []}),
    stunt:expect(shigoto_dashboard, batch_stats, 0, {ok, []}),
    stunt:expect(shigoto_dashboard, search_jobs, fun(F) ->
        {ok, [
            #{
                id => 1,
                state => ~"available",
                worker => ~"w",
                queue => ~"default",
                attempt => 0,
                max_attempts => 3,
                inserted_at => undefined,
                filters => F
            }
        ]}
    end),
    ok.

cleanup(_) ->
    stunt:unload(shigoto_dashboard),
    application:unset_env(shigoto_board, prefix).

index_returns_full_page() ->
    {status, 200, Headers, Body, _Req} = ?M:index(#{}),
    ?assertMatch(#{~"content-security-policy" := _}, Headers),
    ?assert(is_binary(Body)),
    ?assert(binary:match(Body, ~"<!DOCTYPE html>") =/= nomatch),
    ?assert(binary:match(Body, ~"/shigoto/sse/overview") =/= nomatch).

jobs_uses_qs_filters() ->
    {status, 200, _H, Body, _Req} = ?M:jobs(#{qs => ~"state=available&page=2"}),
    %% stream path carries the filters + page
    ?assert(binary:match(Body, ~"/sse/jobs?state=available&amp;page=2") =/= nomatch),
    %% search was called with the parsed filter + correct offset
    History = stunt:history(shigoto_dashboard),
    ?assert(
        lists:any(
            fun
                ({_, {_, search_jobs, [F]}, _}) when is_map(F) ->
                    maps:get(state, F, undefined) =:= ~"available" andalso
                        maps:get(offset, F, undefined) =:= 25;
                (_) ->
                    false
            end,
            History
        )
    ).

a_read_only_request_gets_pages_without_buttons() ->
    ReadOnly = #{auth_data => #{user => ~"vera", shigoto_board_read_only => true}},
    stunt:expect(shigoto_dashboard, search_jobs, 1, {ok, [#{id => 1, state => ~"discarded"}]}),
    [
        begin
            {status, 200, _, Viewer, _} = ?M:Page(ReadOnly#{qs => ~""}),
            {status, 200, _, Operator, _} = ?M:Page(#{qs => ~"", auth_data => #{user => ~"olive"}}),
            ?assertEqual({Page, nomatch}, {Page, binary:match(Viewer, ~"data-board-action")}),
            ?assertNotEqual({Page, nomatch}, {Page, binary:match(Operator, ~"data-board-action")}),
            ?assertNotEqual({Page, nomatch}, {Page, binary:match(Viewer, ~"data-board-stream")})
        end
     || Page <- [queues, jobs, dlq]
    ],
    ?assertEqual(
        iolist_to_binary(?M:page_inner(dlq, undefined)),
        iolist_to_binary(?M:page_inner(dlq, undefined, operator))
    ),
    ?assertNotEqual(
        iolist_to_binary(?M:page_inner(dlq, undefined, viewer)),
        iolist_to_binary(?M:page_inner(dlq, undefined, operator))
    ).

a_dashboard_error_is_shown_not_empty_tables() ->
    Refused =
        {error,
            {pgsql_error, #{
                code => ~"57P01", message => ~"terminating connection", detail => ~"card=4111"
            }}},
    Reads = [
        {overview, undefined, job_counts, 0, {ok, #{}}},
        {overview, undefined, queue_stats, 0, {ok, []}},
        {overview, undefined, worker_stats, 0, {ok, []}},
        {overview, undefined, stale_jobs, 0, {ok, []}},
        {queues, undefined, queue_stats, 0, {ok, []}},
        {workers, undefined, worker_stats, 0, {ok, []}},
        {batches, undefined, batch_stats, 0, {ok, []}},
        {failures, undefined, stale_jobs, 0, {ok, []}},
        {dlq, undefined, search_jobs, 1, {ok, []}},
        {jobs, #{}, search_jobs, 1, {ok, []}}
    ],
    [
        begin
            Working = iolist_to_binary(?M:page_inner(Page, Filters)),
            ?assertEqual({Page, Read, nomatch}, {Page, Read, binary:match(Working, ~"could not")}),
            stunt:expect(shigoto_dashboard, Read, Arity, Answer),
            Inner = iolist_to_binary(?M:page_inner(Page, Filters, Role)),
            stunt:expect(shigoto_dashboard, Read, Arity, Read0),
            ?assertEqual(
                {Page, Read, Role,
                    <<"<div class=\"alert alert-red\">This page could not be read from Shigoto: ",
                        Why/binary, ". It shows nothing until it can.</div>">>},
                {Page, Read, Role, Inner}
            )
        end
     || {Page, Filters, Read, Arity, Read0} <- Reads,
        Role <- [operator, viewer],
        {Answer, Why} <- [
            {Refused, ~"the database refused it (SQLSTATE 57P01)"},
            {{error, no_connection}, ~"Shigoto answered no_connection"},
            {{error, {timeout, ~"<b>card=4111</b>"}}, ~"Shigoto answered timeout"},
            {{error, ~"<b>card=4111</b>"}, ~"it failed for a reason the board does not know"},
            {unexpected, ~"it failed for a reason the board does not know"},
            {{ok, not_rows}, ~"it failed for a reason the board does not know"}
        ]
    ],
    stunt:expect(shigoto_dashboard, queue_stats, 0, Refused),
    {status, 200, _Headers, Body, _Req} = ?M:queues(#{}),
    ?assertNotEqual(nomatch, binary:match(Body, ~"could not be read from Shigoto")),
    ?assertNotEqual(nomatch, binary:match(Body, ~"data-board-stream")),
    ?assertEqual(nomatch, binary:match(Body, ~"4111")).

dlq_queries_discarded_state() ->
    _ = iolist_to_binary(?M:page_inner(dlq, undefined)),
    History = stunt:history(shigoto_dashboard),
    ?assert(
        lists:any(
            fun
                ({_, {_, search_jobs, [F]}, _}) when is_map(F) ->
                    maps:get(state, F, undefined) =:= ~"discarded";
                (_) ->
                    false
            end,
            History
        )
    ).

an_invalid_shigoto_setting_is_named_on_the_page() ->
    Refused = fun() -> error({shigoto_config, {invalid, pool, ~"<script>alert(1)</script>"}}) end,
    stunt:expect(shigoto_dashboard, queue_stats, Refused),
    stunt:expect(shigoto_dashboard, search_jobs, fun(_Filters) -> Refused() end),
    Alert = ~"<div class=\"alert alert-red\">The Shigoto setting pool is invalid.",
    [
        begin
            Inner = iolist_to_binary(?M:page_inner(Page, Filters)),
            ?assertMatch({Page, <<Alert:(byte_size(Alert))/binary, _/binary>>}, {Page, Inner}),
            ?assertEqual({Page, nomatch}, {Page, binary:match(Inner, ~"script")})
        end
     || {Page, Filters} <- [
            {overview, undefined}, {queues, undefined}, {jobs, #{}}, {dlq, undefined}
        ]
    ],
    {status, 200, _Headers, Body, _Req} = ?M:queues(#{}),
    ?assertNotEqual(nomatch, binary:match(Body, Alert)),
    stunt:expect(shigoto_dashboard, queue_stats, fun() -> error(badarg) end),
    ?assertError(badarg, ?M:page_inner(queues, undefined)).
