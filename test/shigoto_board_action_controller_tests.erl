-module(shigoto_board_action_controller_tests).
-include_lib("eunit/include/eunit.hrl").

-define(M, shigoto_board_action_controller).
-define(JOBS, shigoto_board_action_controller_tests_jobs).

action_test_() ->
    {foreach, fun setup/0, fun cleanup/1, [
        fun pause_calls_shigoto_and_patches/0,
        fun resume_calls_shigoto/0,
        fun retry_calls_shigoto_with_pool/0,
        fun cancel_calls_shigoto/0,
        fun bad_job_id_is_rejected/0,
        fun redrive_retries_single_job/0,
        fun redrive_all_asks_before_it_does_anything/0,
        fun redrive_all_confirmed_retries_each_job/0,
        fun redrive_all_is_bounded/0,
        fun redrive_all_does_what_was_confirmed/0,
        fun a_batch_behind_many_newer_jobs_is_still_found/0,
        fun redrive_all_stops_at_the_first_failure/0,
        fun redrive_all_with_nothing_discarded_says_so/0,
        fun a_confirmation_that_does_not_hold_changes_nothing/0,
        fun a_confirmation_works_once/0,
        fun a_replay_on_another_node_redrives_nothing/0,
        fun jobs_discarded_after_the_question_are_not_redriven/0,
        fun a_job_discarded_inside_the_batch_refuses_the_confirmation/0,
        fun a_job_that_ran_again_refuses_the_confirmation/0,
        fun a_confirmation_belongs_to_the_client_the_hook_named/0,
        fun only_jobs_that_moved_are_counted/0,
        fun a_read_only_request_never_reaches_shigoto/0,
        fun redrive_bad_job_id_is_rejected/0,
        fun unknown_queue_is_rejected/0,
        fun queue_name_is_percent_decoded/0,
        fun a_control_character_in_a_queue_name_is_refused/0,
        fun a_control_character_in_the_query_string_is_refused/0,
        fun a_page_beyond_the_last_is_refused/0,
        fun a_query_string_that_does_not_parse_is_refused/0,
        fun fanout_queue_is_accepted/0,
        fun job_id_must_be_a_positive_integer/0,
        fun unverified_request_never_reaches_shigoto/0,
        fun a_successful_action_clears_the_notice/0,
        fun a_refused_statement_is_reported_without_its_text/0,
        fun an_error_is_reported_by_its_tag_only/0,
        fun a_raise_is_reported_not_crashed_on/0,
        fun a_queue_not_running_here_is_reported/0,
        fun an_invalid_setting_is_named/0,
        fun an_invalid_queues_setting_is_named/0
    ]}.

setup() ->
    application:set_env(shigoto_board, prefix, ~"/shigoto"),
    meck:new(shigoto, [non_strict]),
    meck:expect(shigoto, pause_queue, 1, ok),
    meck:expect(shigoto, resume_queue, 1, ok),
    meck:expect(shigoto, retry, 2, ok),
    meck:expect(shigoto, cancel, 2, ok),
    meck:new(shigoto_config, [non_strict]),
    meck:expect(shigoto_config, pool, 0, my_pool),
    meck:expect(shigoto_config, queues, 0, [{~"default", 10}, {~"mailers", 5}]),
    meck:expect(shigoto_config, fanout_queues, 0, [{~"broadcast", 2, #{}}]),
    meck:expect(shigoto_config, encryption_keys, 0, []),
    meck:expect(shigoto_config, encryption_key, 0, undefined),
    meck:new(shigoto_dashboard, [non_strict]),
    meck:expect(shigoto_dashboard, queue_stats, 0, {ok, []}),
    _ = ets:new(?JOBS, [named_table, public, ordered_set]),
    ok = shigoto_board_confirm:new_table(),
    meck:expect(shigoto_dashboard, search_jobs, fun search_jobs/1),
    meck:expect(shigoto, retry, fun retry/2),
    meck:expect(shigoto, get_job, fun get_job/1),
    shigoto_board_test_log:start().

cleanup(Log) ->
    shigoto_board_test_log:stop(Log),
    true = ets:delete(?JOBS),
    _ = [ets:delete(shigoto_board_confirm) || ets:whereis(shigoto_board_confirm) =/= undefined],
    meck:unload([shigoto, shigoto_config, shigoto_dashboard]),
    application:unset_env(shigoto_board, redrive_all_max),
    application:unset_env(shigoto_board, confirm_secret),
    application:unset_env(shigoto_board, prefix).

req(Bindings, Qs) ->
    same_origin(#{bindings => Bindings, qs => Qs}).

same_origin(Req) ->
    Token = binary:copy(~"t", 43),
    Req#{
        headers => #{
            ~"host" => ~"board.test",
            ~"sec-fetch-site" => ~"same-origin",
            ~"cookie" => <<"shigoto_board_csrf=", Token/binary>>,
            ~"x-csrf-token" => Token
        }
    }.

pause_calls_shigoto_and_patches() ->
    {status, 200, Headers, Body} = ?M:pause_queue(req(#{~"queue" => ~"default"}, ~"")),
    ?assertEqual(~"default", meck:capture(first, shigoto, pause_queue, ['_'], 1)),
    ?assertMatch(#{~"content-type" := _}, Headers),
    ?assert(is_binary(Body)).

resume_calls_shigoto() ->
    {status, 200, _, _} = ?M:resume_queue(req(#{~"queue" => ~"mailers"}, ~"")),
    ?assertEqual(~"mailers", meck:capture(first, shigoto, resume_queue, ['_'], 1)).

retry_calls_shigoto_with_pool() ->
    {status, 200, _, _} = ?M:retry(req(#{~"id" => ~"42"}, ~"state=retryable&page=1")),
    ?assertEqual(my_pool, meck:capture(first, shigoto, retry, ['_', '_'], 1)),
    ?assertEqual(42, meck:capture(first, shigoto, retry, ['_', '_'], 2)).

cancel_calls_shigoto() ->
    {status, 200, _, _} = ?M:cancel(req(#{~"id" => ~"7"}, ~"")),
    ?assertEqual(my_pool, meck:capture(first, shigoto, cancel, ['_', '_'], 1)),
    ?assertEqual(7, meck:capture(first, shigoto, cancel, ['_', '_'], 2)).

bad_job_id_is_rejected() ->
    ?assertEqual({status, 400}, ?M:retry(req(#{~"id" => ~"notanint"}, ~""))),
    ?assertEqual(0, meck:num_calls(shigoto, retry, ['_', '_'])).

redrive_retries_single_job() ->
    {status, 200, _, _} = ?M:redrive(req(#{~"id" => ~"11"}, ~"")),
    ?assertEqual(my_pool, meck:capture(first, shigoto, retry, ['_', '_'], 1)),
    ?assertEqual(11, meck:capture(first, shigoto, retry, ['_', '_'], 2)).

redrive_all_asks_before_it_does_anything() ->
    discarded([9, 7, 4]),
    Response = ?M:redrive_all(req(#{}, ~"")),
    [Notice] = notices(Response),
    ?assertMatch(
        <<"<div class=\"alert alert-blue\">Redrive 3 discarded jobs? <button ", _/binary>>,
        Notice
    ),
    ?assertMatch(
        <<"/shigoto/dlq/redrive-all?confirm=", _:43/binary, "&nonce=", _:12/binary,
            "&from=4&through=9&count=3&jobs=", _:43/binary, "&expires=", _/binary>>,
        confirm_url(Response)
    ),
    ?assertEqual(
        #{state => ~"discarded", limit => 101, offset => 0},
        meck:capture(first, shigoto_dashboard, search_jobs, ['_'], 1)
    ),
    discarded([5]),
    ?assertMatch(
        [<<"<div class=\"alert alert-blue\">Redrive 1 discarded job? <button ", _/binary>>],
        notices(?M:redrive_all(req(#{}, ~"")))
    ),
    ?assertEqual(0, meck:num_calls(shigoto, '_', '_')).

redrive_all_confirmed_retries_each_job() ->
    discarded([9, 7, 4]),
    Response = ?M:redrive_all(confirmed(?M:redrive_all(req(#{}, ~"")))),
    ?assertEqual(info(~"Redrove 3 discarded jobs."), notices(Response)),
    ?assertEqual([[my_pool, 9], [my_pool, 7], [my_pool, 4]], retried()),
    ?assertEqual([~"available", ~"available", ~"available"], [state(Id) || Id <- [9, 7, 4]]).

redrive_all_is_bounded() ->
    application:set_env(shigoto_board, redrive_all_max, 2),
    discarded([9, 7, 4]),
    Asked = ?M:redrive_all(req(#{}, ~"")),
    [Notice] = notices(Asked),
    ?assertMatch(
        <<"<div class=\"alert alert-blue\">There are more than 2 discarded jobs and one ",
            "confirmation redrives at most that many. Redrive the newest 2 discarded jobs? ",
            _/binary>>,
        Notice
    ),
    ?assertEqual(
        #{state => ~"discarded", limit => 3, offset => 0},
        meck:capture(first, shigoto_dashboard, search_jobs, ['_'], 1)
    ),
    ?assertEqual(info(~"Redrove 2 discarded jobs."), notices(?M:redrive_all(confirmed(Asked)))),
    ?assertEqual([[my_pool, 9], [my_pool, 7]], retried()),
    ?assertEqual(~"discarded", state(4)),
    [
        begin
            application:set_env(shigoto_board, redrive_all_max, Invalid),
            ?assertEqual({Invalid, 100}, {Invalid, shigoto_board:redrive_all_max()})
        end
     || Invalid <- [0, -1, 1001, all, infinity, ~"5", 2.0]
    ].

redrive_all_does_what_was_confirmed() ->
    discarded([9, 7]),
    Asked = ?M:redrive_all(req(#{}, ~"")),
    application:set_env(shigoto_board, redrive_all_max, 1),
    ?assertMatch(
        [
            <<"<div class=\"alert alert-red\">Nothing was redriven: the discarded jobs are not ",
                _/binary>>
        ],
        notices(?M:redrive_all(confirmed(Asked)))
    ),
    ?assertEqual([], retried()).

a_batch_behind_many_newer_jobs_is_still_found() ->
    application:set_env(shigoto_board, redrive_all_max, 2),
    discarded([9, 7, 4]),
    Asked = ?M:redrive_all(req(#{}, ~"")),
    [job_is(Id, ~"discarded") || Id <- lists:seq(10, 30)],
    ?assertEqual(info(~"Redrove 2 discarded jobs."), notices(?M:redrive_all(confirmed(Asked)))),
    ?assertEqual([[my_pool, 9], [my_pool, 7]], retried()),
    discarded([9, 7, 4]),
    Later = ?M:redrive_all(req(#{}, ~"")),
    [job_is(Id, ~"discarded") || Id <- lists:seq(10, 60)],
    meck:reset(shigoto),
    ?assertMatch(
        [
            <<"<div class=\"alert alert-red\">Nothing was redriven: the discarded jobs are not ",
                _/binary>>
        ],
        notices(?M:redrive_all(confirmed(Later)))
    ),
    ?assertEqual([], retried()).

redrive_all_stops_at_the_first_failure() ->
    discarded([9, 7, 4]),
    Asked = ?M:redrive_all(req(#{}, ~"")),
    meck:expect(shigoto, retry, fun
        (Pool, 9) -> retry(Pool, 9);
        (_Pool, _Id) -> {error, {pgsql_error, #{code => ~"57014", detail => ~"card=4111"}}}
    end),
    ?assertEqual(
        alert(
            ~"Redrove 1 of 3 discarded jobs, then stopped: the database refused it (SQLSTATE 57014)."
        ),
        notices(?M:redrive_all(confirmed(Asked)))
    ),
    ?assertEqual([[my_pool, 9], [my_pool, 7]], retried()).

redrive_all_with_nothing_discarded_says_so() ->
    ?assertEqual(
        [~"<div class=\"alert alert-blue\">There are no discarded jobs to redrive.</div>"],
        notices(?M:redrive_all(req(#{}, ~"")))
    ),
    discarded([9]),
    Asked = ?M:redrive_all(req(#{}, ~"")),
    discarded([]),
    ?assertMatch(
        [
            <<"<div class=\"alert alert-red\">Nothing was redriven: the discarded jobs are not ",
                _/binary>>
        ],
        notices(?M:redrive_all(confirmed(Asked)))
    ),
    ?assertEqual(0, meck:num_calls(shigoto, '_', '_')).

a_confirmation_that_does_not_hold_changes_nothing() ->
    discarded([9, 7, 4]),
    Asked = ?M:redrive_all(req(#{}, ~"")),
    #{qs := Qs} = Confirmed = confirmed(Asked),
    [Mac, Nonce, From, Through, Count, Jobs, Expires] = [
        Value
     || {_Name, <<Value/binary>>} <- cow_qs:parse_qs(Qs)
    ],
    Scope = #{from => 4, through => 9, count => 3, jobs => Jobs},
    Flipped = <<(binary:first(Mac) bxor 1), (binary:part(Mac, 1, 42))/binary>>,
    Past = integer_to_binary(erlang:system_time(second) - 1),
    Expired = shigoto_board_confirm:issue(Confirmed, Scope, binary_to_integer(Past)),
    OtherBrowser = maps:update_with(
        headers,
        fun(Headers) ->
            Token = binary:copy(~"u", 43),
            Headers#{
                ~"cookie" => <<"shigoto_board_csrf=", Token/binary>>, ~"x-csrf-token" => Token
            }
        end,
        Confirmed
    ),
    With = fun(Name, Value) ->
        Confirmed#{
            qs := qs(
                maps:merge(
                    #{
                        confirm => Mac,
                        nonce => Nonce,
                        from => From,
                        through => Through,
                        count => Count,
                        jobs => Jobs,
                        expires => Expires
                    },
                    #{Name => Value}
                )
            )
        }
    end,
    Refused = [
        With(confirm, Flipped),
        With(from, ~"3"),
        With(from, ~"10"),
        With(through, ~"99"),
        With(count, ~"100"),
        With(jobs, shigoto_board_confirm:jobs([{9, 1}, {7, 1}])),
        With(jobs, ~""),
        With(nonce, binary:copy(~"A", 12)),
        With(nonce, ~""),
        With(expires, integer_to_binary(binary_to_integer(Expires) + 60)),
        With(confirm, ~""),
        With(confirm, binary:copy(~"A", 43)),
        With(through, ~"0"),
        With(count, ~"x"),
        Confirmed#{qs := <<"confirm=", Mac/binary>>},
        Confirmed#{qs := ~"confirm"},
        Confirmed#{qs := Expired},
        OtherBrowser
    ],
    [
        ?assertEqual(
            {maps:get(qs, Req), [
                ~"<div class=\"alert alert-red\">Nothing was redriven: that confirmation is no longer valid. Ask again.</div>"
            ]},
            {maps:get(qs, Req), notices(?M:redrive_all(Req))}
        )
     || Req <- Refused
    ],
    application:set_env(shigoto_board, confirm_secret, binary:copy(~"k", 32)),
    ?assertMatch(
        [<<"<div class=\"alert alert-red\">Nothing was redriven", _/binary>>],
        notices(?M:redrive_all(Confirmed))
    ),
    ?assertEqual(0, meck:num_calls(shigoto, '_', '_')),
    application:unset_env(shigoto_board, confirm_secret),
    {status, 200, _, _} = ?M:redrive_all(Confirmed),
    ?assertEqual(3, meck:num_calls(shigoto, retry, '_')),
    true = ets:delete(shigoto_board_confirm),
    discarded([8, 6, 3]),
    ?assertEqual(
        alert(~"Nothing was redriven: that confirmation is no longer valid. Ask again."),
        notices(?M:redrive_all(confirmed(?M:redrive_all(req(#{}, ~"")))))
    ),
    ?assertEqual(3, meck:num_calls(shigoto, retry, '_')).

a_confirmation_works_once() ->
    discarded([9, 7, 4]),
    Confirmed = confirmed(?M:redrive_all(req(#{}, ~""))),
    ?assertEqual(info(~"Redrove 3 discarded jobs."), notices(?M:redrive_all(Confirmed))),
    [job_is(Id, ~"discarded") || Id <- [9, 7, 4]],
    ?assertEqual(
        info(~"That confirmation was already used. Nothing more was redriven."),
        notices(?M:redrive_all(Confirmed))
    ),
    ?assertEqual([[my_pool, 9], [my_pool, 7], [my_pool, 4]], retried()),
    ?assertEqual([~"discarded", ~"discarded", ~"discarded"], [state(Id) || Id <- [9, 7, 4]]).

a_replay_on_another_node_redrives_nothing() ->
    discarded([12, 9, 7, 4]),
    application:set_env(shigoto_board, redrive_all_max, 2),
    Confirmed = confirmed(?M:redrive_all(req(#{}, ~""))),
    ?assertEqual(info(~"Redrove 2 discarded jobs."), notices(?M:redrive_all(Confirmed))),
    true = ets:delete_all_objects(shigoto_board_confirm),
    ?assertMatch(
        [
            <<"<div class=\"alert alert-red\">Nothing was redriven: the discarded jobs are not ",
                _/binary>>
        ],
        notices(?M:redrive_all(Confirmed))
    ),
    ?assertEqual([[my_pool, 12], [my_pool, 9]], retried()),
    ?assertEqual([~"discarded", ~"discarded"], [state(Id) || Id <- [7, 4]]).

jobs_discarded_after_the_question_are_not_redriven() ->
    discarded([9, 7]),
    Confirmed = confirmed(?M:redrive_all(req(#{}, ~""))),
    [job_is(Id, ~"discarded") || Id <- [15, 12, 4, 2]],
    ?assertEqual(info(~"Redrove 2 discarded jobs."), notices(?M:redrive_all(Confirmed))),
    ?assertEqual([[my_pool, 9], [my_pool, 7]], retried()),
    ?assertEqual(
        [~"discarded", ~"discarded", ~"discarded", ~"discarded"],
        [state(Id) || Id <- [15, 12, 4, 2]]
    ).

a_job_discarded_inside_the_batch_refuses_the_confirmation() ->
    discarded([9, 7]),
    Confirmed = confirmed(?M:redrive_all(req(#{}, ~""))),
    job_is(8, ~"discarded"),
    ?assertEqual(
        alert(
            ~"Nothing was redriven: the discarded jobs are not the ones you were asked about any more. Ask again."
        ),
        notices(?M:redrive_all(Confirmed))
    ),
    ?assertEqual([], retried()).

a_job_that_ran_again_refuses_the_confirmation() ->
    discarded([9, 7]),
    Confirmed = confirmed(?M:redrive_all(req(#{}, ~""))),
    job_is(7, ~"discarded", 2),
    ?assertMatch(
        [
            <<"<div class=\"alert alert-red\">Nothing was redriven: the discarded jobs are not ",
                _/binary>>
        ],
        notices(?M:redrive_all(Confirmed))
    ),
    ?assertEqual([], retried()).

a_confirmation_belongs_to_the_client_the_hook_named() ->
    discarded([9, 7]),
    As = fun(Req, Client) -> Req#{auth_data => #{shigoto_board_client => Client}} end,
    Confirmed = confirmed(?M:redrive_all(As(req(#{}, ~""), ~"ada"))),
    [
        ?assertEqual(
            {Other,
                alert(~"Nothing was redriven: that confirmation is no longer valid. Ask again.")},
            {Other, notices(?M:redrive_all(Other))}
        )
     || Other <- [As(Confirmed, ~"bob"), As(Confirmed, ada), Confirmed]
    ],
    ?assertEqual([], retried()),
    ?assertEqual(
        info(~"Redrove 2 discarded jobs."), notices(?M:redrive_all(As(Confirmed, ~"ada")))
    ).

only_jobs_that_moved_are_counted() ->
    discarded([9, 7, 4]),
    Confirmed = confirmed(?M:redrive_all(req(#{}, ~""))),
    meck:expect(shigoto, retry, fun
        (_Pool, 7) -> ok;
        (Pool, Id) -> retry(Pool, Id)
    end),
    ?assertEqual(
        info(~"Redrove 2 of 3 discarded jobs: the others were no longer discarded."),
        notices(?M:redrive_all(Confirmed))
    ),
    discarded([5]),
    Gone = confirmed(?M:redrive_all(req(#{}, ~""))),
    meck:expect(shigoto, retry, fun(_Pool, 5) ->
        true = ets:delete(?JOBS, 5),
        ok
    end),
    ?assertEqual(
        info(~"Redrove 0 of 1 discarded job: the others were no longer discarded."),
        notices(?M:redrive_all(Gone))
    ).

a_read_only_request_never_reaches_shigoto() ->
    discarded([9, 7, 4]),
    Confirmed = confirmed(?M:redrive_all(req(#{}, ~""))),
    [
        ?assertEqual(
            {Action, {status, 403}},
            {Action, ?M:Action(Req#{auth_data => #{shigoto_board_read_only => true}})}
        )
     || {Action, Req} <- [{redrive_all, Confirmed} | actions()]
    ],
    ?assertEqual(0, meck:num_calls(shigoto, '_', '_')),
    [
        ?assertMatch(
            {AuthData, {status, 200, _, _}},
            {AuthData, ?M:cancel((req(#{~"id" => ~"7"}, ~""))#{auth_data => AuthData})}
        )
     || AuthData <- [
            #{shigoto_board_read_only => false},
            #{user => ~"ops"},
            ~"ops",
            shigoto_board_read_only,
            [{shigoto_board_read_only, true}]
        ]
    ].

redrive_bad_job_id_is_rejected() ->
    ?assertEqual({status, 400}, ?M:redrive(req(#{~"id" => ~"nope"}, ~""))),
    ?assertEqual(0, meck:num_calls(shigoto, retry, ['_', '_'])).

unknown_queue_is_rejected() ->
    [
        begin
            ?assertEqual(
                {Name, {status, 404}}, {Name, ?M:pause_queue(req(#{~"queue" => Name}, ~""))}
            ),
            ?assertEqual(
                {Name, {status, 404}}, {Name, ?M:resume_queue(req(#{~"queue" => Name}, ~""))}
            )
        end
     || Name <- [
            ~"nope",
            ~"",
            ~"Default",
            ~"default/../mailers",
            ~"x%27%29%3Balert%281%29%3B%2F%2F",
            ~"%zz",
            ~"%ff%fe"
        ]
    ],
    ?assertEqual({status, 404}, ?M:pause_queue(same_origin(#{bindings => #{~"queue" => 42}}))),
    ?assertEqual({status, 404}, ?M:pause_queue(same_origin(#{}))),
    ?assertEqual(0, meck:num_calls(shigoto, pause_queue, '_')),
    ?assertEqual(0, meck:num_calls(shigoto, resume_queue, '_')).

queue_name_is_percent_decoded() ->
    meck:expect(shigoto_config, queues, 0, [{~"nightly reports/eu", 1}]),
    {status, 200, _, _} = ?M:pause_queue(req(#{~"queue" => ~"nightly%20reports%2Feu"}, ~"")),
    ?assertEqual(~"nightly reports/eu", meck:capture(first, shigoto, pause_queue, ['_'], 1)).

a_control_character_in_a_queue_name_is_refused() ->
    [
        ?assertEqual({Name, {status, 400}}, {Name, ?M:Action(req(#{~"queue" => Name}, ~""))})
     || Name <- [~"default%00", ~"default%0D", ~"%0Adefault", ~"default%7F", ~"de%09fault"],
        Action <- [pause_queue, resume_queue]
    ],
    ?assertEqual(0, meck:num_calls(shigoto, '_', '_')).

a_control_character_in_the_query_string_is_refused() ->
    [
        ?assertEqual({Qs, {status, 400}}, {Qs, ?M:Action(req(#{~"id" => ~"42"}, Qs))})
     || Qs <- [~"queue=a%0Db", ~"worker=%0A", ~"state=%00", ~"page=1%7F", ~"other=%1F", ~"%0D=1"],
        Action <- [retry, cancel]
    ],
    ?assertEqual(0, meck:num_calls(shigoto, '_', '_')).

a_query_string_that_does_not_parse_is_refused() ->
    [
        ?assertEqual(
            {Action, Qs, {status, 400}}, {Action, Qs, ?M:Action(req(#{~"id" => ~"42"}, Qs))}
        )
     || Qs <- [~"queue=%ZZ", ~"confirm=%", ~"%4=1"],
        Action <- [retry, cancel, redrive_all]
    ],
    ?assertEqual(0, meck:num_calls(shigoto, '_', '_')),
    ?assertEqual(0, meck:num_calls(shigoto_dashboard, '_', '_')).

a_page_beyond_the_last_is_refused() ->
    [
        ?assertEqual({Action, {status, 400}}, {Action, ?M:Action(req(#{~"id" => ~"42"}, Qs))})
     || Qs <- [~"page=401", ~"state=retryable&page=99999999999999999999"],
        Action <- [retry, cancel]
    ],
    ?assertEqual(0, meck:num_calls(shigoto, '_', '_')),
    ?assertMatch({status, 200, _, _}, ?M:retry(req(#{~"id" => ~"42"}, ~"page=400"))).

fanout_queue_is_accepted() ->
    {status, 200, _, _} = ?M:resume_queue(req(#{~"queue" => ~"broadcast"}, ~"")),
    ?assertEqual(~"broadcast", meck:capture(first, shigoto, resume_queue, ['_'], 1)).

job_id_must_be_a_positive_integer() ->
    [
        begin
            ?assertEqual({Id, {status, 400}}, {Id, ?M:retry(req(#{~"id" => Id}, ~""))}),
            ?assertEqual({Id, {status, 400}}, {Id, ?M:cancel(req(#{~"id" => Id}, ~""))}),
            ?assertEqual({Id, {status, 400}}, {Id, ?M:redrive(req(#{~"id" => Id}, ~""))})
        end
     || Id <- [
            ~"",
            ~"0",
            ~"-1",
            ~"+5",
            ~"1e3",
            ~"0x10",
            ~" 7",
            ~"7 ",
            ~"7;drop",
            ~"7%20",
            ~"1234567890123456789",
            ~"٧"
        ]
    ],
    ?assertEqual(0, meck:num_calls(shigoto, retry, '_')),
    ?assertEqual(0, meck:num_calls(shigoto, cancel, '_')).

unverified_request_never_reaches_shigoto() ->
    Bare = #{bindings => #{~"queue" => ~"default", ~"id" => ~"42"}, qs => ~"", headers => #{}},
    [
        ?assertEqual({Action, {status, 403}}, {Action, ?M:Action(Bare)})
     || Action <- [pause_queue, resume_queue, retry, cancel, redrive, redrive_all]
    ],
    ?assertEqual(0, meck:num_calls(shigoto, '_', '_')).

a_successful_action_clears_the_notice() ->
    [
        ?assertEqual({Action, [~""]}, {Action, notices(?M:Action(Req))})
     || {Action, Req} <- actions(), Action =/= redrive_all
    ].

a_refused_statement_is_reported_without_its_text() ->
    Refused =
        {error,
            {pgsql_error, #{
                code => ~"23514",
                constraint => ~"shigoto_jobs_check",
                severity => ~"ERROR",
                message => ~"new row violates check constraint",
                detail => ~"Failing row contains (42, card=4111111111111111)."
            }}},
    meck:expect(shigoto, retry, 2, Refused),
    meck:expect(shigoto, cancel, 2, Refused),
    ?assertEqual(
        [
            ~"<div class=\"alert alert-red\">Could not retry job 42: the database refused it (SQLSTATE 23514).</div>"
        ],
        notices(?M:retry(req(#{~"id" => ~"42"}, ~"")))
    ),
    ?assertEqual(
        [
            ~"<div class=\"alert alert-red\">Could not cancel job 7: the database refused it (SQLSTATE 23514).</div>"
        ],
        notices(?M:cancel(req(#{~"id" => ~"7"}, ~"")))
    ),
    ?assertEqual(
        [
            ~"<div class=\"alert alert-red\">Could not redrive job 11: the database refused it (SQLSTATE 23514).</div>"
        ],
        notices(?M:redrive(req(#{~"id" => ~"11"}, ~"")))
    ),
    discarded([9, 7]),
    Asked = ?M:redrive_all(req(#{}, ~"")),
    {status, 200, _, Redriven} = ?M:redrive_all(confirmed(Asked)),
    ?assertNotEqual(
        nomatch,
        binary:match(
            Redriven,
            ~"Redrove 0 of 2 discarded jobs, then stopped: the database refused it (SQLSTATE 23514)."
        )
    ),
    Again = ?M:redrive_all(req(#{}, ~"")),
    meck:expect(shigoto_dashboard, search_jobs, 1, Refused),
    Unread = [
        ~"<div class=\"alert alert-red\">Could not read the discarded jobs: the database refused it (SQLSTATE 23514).</div>"
    ],
    ?assertEqual(Unread, notices(?M:redrive_all(req(#{}, ~"")))),
    ?assertEqual(Unread, notices(?M:redrive_all(confirmed(Again)))),
    {status, 200, _, Asking} = ?M:redrive_all(req(#{}, ~"")),
    Logged = shigoto_board_test_log:events(),
    ?assertEqual(
        [{error, ~"shigoto_board_action_failed", {sqlstate, ~"23514"}}],
        lists:usort([
            {Level, Msg, Reason}
         || #{level := Level, msg := Msg, reason := Reason} <- Logged
        ])
    ),
    [
        ?assertEqual({Leaked, nomatch}, {Leaked, binary:match(Body, Leaked)})
     || Body <- [Redriven, Asking, iolist_to_binary(io_lib:format(~"~0tp", [Logged]))],
        Leaked <- [~"4111", ~"Failing row", ~"violates", ~"shigoto_jobs_check"]
    ].

an_error_is_reported_by_its_tag_only() ->
    Script = ~"<script>alert(1)</script>",
    [
        begin
            meck:expect(shigoto, retry, 2, {error, Reason}),
            ?assertEqual(
                {Reason, [
                    <<"<div class=\"alert alert-red\">Could not retry job 42: ", Why/binary,
                        ".</div>">>
                ]},
                {Reason, notices(?M:retry(req(#{~"id" => ~"42"}, ~"")))}
            )
        end
     || {Reason, Why} <- [
            {args_filter_unsupported_with_encryption,
                ~"Shigoto answered args_filter_unsupported_with_encryption"},
            {{reserved_key, meta, Script}, ~"Shigoto answered reserved_key"},
            {{too_many_unique_locks, 2000, 1000}, ~"Shigoto answered too_many_unique_locks"},
            {{invalid_unique_states, [Script]}, ~"Shigoto answered invalid_unique_states"},
            {{lock_timeout, unique}, ~"Shigoto answered lock_timeout"},
            {{pgsql_error, #{code => Script}}, ~"the database refused it"},
            {{pgsql_error, Script}, ~"Shigoto answered pgsql_error"},
            {Script, ~"it failed for a reason the board does not know"},
            {{Script, Script}, ~"it failed for a reason the board does not know"},
            {'<script>alert(1)</script>', ~"Shigoto answered &lt;script&gt;alert(1)&lt;/script&gt;"}
        ]
    ],
    meck:expect(shigoto, retry, 2, unexpected),
    ?assertMatch(
        [<<"<div class=\"alert alert-red\">Could not retry job 42: it failed for ", _/binary>>],
        notices(?M:retry(req(#{~"id" => ~"42"}, ~"")))
    ).

a_raise_is_reported_not_crashed_on() ->
    Raises = [
        {
            fun() -> error({shigoto_db, {commit_unknown, timeout}}) end,
            ~"Shigoto answered commit_unknown"
        },
        {
            fun() -> error({badmatch, {error, {pgsql_error, #{detail => ~"card=4111"}}}}) end,
            ~"Shigoto answered badmatch"
        },
        {
            fun() -> exit({timeout, {gen_server, call, [queue, pause]}}) end,
            ~"Shigoto answered timeout"
        },
        {fun() -> throw(~"card=4111") end, ~"it failed for a reason the board does not know"}
    ],
    [
        begin
            meck:expect(shigoto, cancel, fun(_Pool, _Id) -> Raise() end),
            meck:expect(shigoto, pause_queue, fun(_Queue) -> Raise() end),
            ?assertEqual(
                [
                    <<"<div class=\"alert alert-red\">Could not cancel job 7: ", Why/binary,
                        ".</div>">>
                ],
                notices(?M:cancel(req(#{~"id" => ~"7"}, ~"")))
            ),
            ?assertEqual(
                [
                    <<"<div class=\"alert alert-red\">Could not pause queue default: ", Why/binary,
                        ".</div>">>
                ],
                notices(?M:pause_queue(req(#{~"queue" => ~"default"}, ~"")))
            )
        end
     || {Raise, Why} <- Raises
    ].

a_queue_not_running_here_is_reported() ->
    meck:expect(shigoto, pause_queue, 1, {error, not_found}),
    meck:expect(shigoto, resume_queue, 1, {error, not_found}),
    ?assertEqual(
        [
            ~"<div class=\"alert alert-red\">Could not pause queue mailers: it is not running on this node.</div>"
        ],
        notices(?M:pause_queue(req(#{~"queue" => ~"mailers"}, ~"")))
    ),
    ?assertEqual(
        [
            ~"<div class=\"alert alert-red\">Could not resume queue mailers: it is not running on this node.</div>"
        ],
        notices(?M:resume_queue(req(#{~"queue" => ~"mailers"}, ~"")))
    ).

an_invalid_setting_is_named() ->
    meck:expect(shigoto_config, pool, fun() ->
        error({shigoto_config, {invalid, pool, ~"<script>alert(1)</script>"}})
    end),
    [
        begin
            {status, 200, _, Body} = ?M:Action(Req),
            ?assertEqual({Action, nomatch}, {Action, binary:match(Body, ~"script")}),
            ?assertMatch(
                {Action, [<<"<div class=\"alert alert-red\">", Did:10/binary, _/binary>>]} when
                    Did =:= ~"Could not " orelse
                        (Action =:= redrive_all andalso Did =:= ~"Redrove 0 "),
                {Action, notices({status, 200, #{}, Body})}
            ),
            ?assertNotEqual(
                {Action, nomatch},
                {Action, binary:match(Body, ~": the Shigoto setting pool is invalid.</div>")}
            )
        end
     || {Action, Req} <- actions(), Action =/= pause_queue, Action =/= resume_queue
    ],
    ?assertEqual(0, meck:num_calls(shigoto, '_', '_')).

an_invalid_queues_setting_is_named() ->
    meck:expect(shigoto_config, queues, fun() ->
        error({shigoto_config, {invalid, queues, not_a_list}})
    end),
    {status, 200, _, Body} = ?M:pause_queue(req(#{~"queue" => ~"default"}, ~"")),
    ?assertEqual(
        [
            ~"<div class=\"alert alert-red\">Nothing was done: the Shigoto setting queues is invalid.</div>"
        ],
        notices({status, 200, #{}, Body})
    ),
    ?assertEqual(nomatch, binary:match(Body, ~"selector #page")),
    ?assertEqual(0, meck:num_calls(shigoto, '_', '_')),
    meck:expect(shigoto_config, queues, 0, [{~"default", 10}]),
    ?assertEqual({status, 404}, ?M:pause_queue(req(#{~"queue" => ~"%zz"}, ~""))).

%% The `redrive_all` here is the confirmed request, the one that acts.
actions() ->
    discarded([9, 7, 4]),
    Confirmed = confirmed(?M:redrive_all(req(#{}, ~""))),
    [
        {pause_queue, req(#{~"queue" => ~"default"}, ~"")},
        {resume_queue, req(#{~"queue" => ~"default"}, ~"")},
        {retry, req(#{~"id" => ~"42"}, ~"")},
        {cancel, req(#{~"id" => ~"7"}, ~"")},
        {redrive, req(#{~"id" => ~"11"}, ~"")},
        {redrive_all, Confirmed}
    ].

%% A job table that answers as Shigoto does: `search_jobs/1` newest first,
%% `retry/2` moves a discarded or cancelled job and answers `ok` either way.
discarded(Ids) ->
    true = ets:delete_all_objects(?JOBS),
    true = ets:insert(?JOBS, [{Id, ~"discarded", 1} || Id <- Ids]),
    ok.

job_is(Id, State) ->
    job_is(Id, State, 1).

job_is(Id, State, Attempt) ->
    true = ets:insert(?JOBS, {Id, State, Attempt}),
    ok.

state(Id) ->
    [{Id, State, _Attempt}] = ets:lookup(?JOBS, Id),
    State.

search_jobs(#{limit := Limit} = Filters) ->
    Matching = [
        #{id => Id, state => State, attempt => Attempt}
     || {Id, State, Attempt} <- lists:reverse(ets:tab2list(?JOBS)),
        State =:= maps:get(state, Filters, State)
    ],
    Offset =
        case Filters of
            #{offset := Given} when is_integer(Given) -> Given;
            _ -> 0
        end,
    {ok, lists:sublist(lists:nthtail(min(Offset, length(Matching)), Matching), Limit)}.

retry(_Pool, Id) ->
    case ets:lookup(?JOBS, Id) of
        [{Id, State, Attempt}] when State =:= ~"discarded"; State =:= ~"cancelled" ->
            true = ets:insert(?JOBS, {Id, ~"available", Attempt}),
            ok;
        _ ->
            ok
    end.

get_job(Id) ->
    case ets:lookup(?JOBS, Id) of
        [{Id, State, Attempt}] -> {ok, #{id => Id, state => State, attempt => Attempt}};
        [] -> {error, not_found}
    end.

info(Text) ->
    [<<"<div class=\"alert alert-blue\">", Text/binary, "</div>">>].

alert(Text) ->
    [<<"<div class=\"alert alert-red\">", Text/binary, "</div>">>].

retried() ->
    [Args || {_Pid, {shigoto, retry, Args}, _Result} <- meck:history(shigoto)].

%% The request the confirm button of a "Redrive all" answer sends.
confirmed(Asked) ->
    <<"/shigoto/dlq/redrive-all?", Qs/binary>> = confirm_url(Asked),
    req(#{}, Qs).

confirm_url({status, 200, _Headers, Body}) ->
    {match, [<<Url/binary>>]} = re:run(Body, ~"data-board-action=\"([^\"]*)\"", [
        {capture, [1], binary}
    ]),
    binary:replace(Url, ~"&amp;", ~"&", [global]).

qs(#{
    confirm := Mac,
    nonce := Nonce,
    from := From,
    through := Through,
    count := Count,
    jobs := Jobs,
    expires := Expires
}) ->
    <<"confirm=", Mac/binary, "&nonce=", Nonce/binary, "&from=", From/binary, "&through=",
        Through/binary, "&count=", Count/binary, "&jobs=", Jobs/binary, "&expires=",
        Expires/binary>>.

%% What the response patches into the notice region, one entry per patch.
notices({status, 200, _Headers, Body}) ->
    [
        binary:part(Region, 0, byte_size(Region) - byte_size(~"</div>"))
     || Event <- binary:split(Body, ~"\n\n", [global, trim_all]),
        <<"data: elements <div id=\"notice\">", Region/binary>> <-
            binary:split(Event, ~"\n", [global])
    ].
