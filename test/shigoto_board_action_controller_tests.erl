-module(shigoto_board_action_controller_tests).
-include_lib("eunit/include/eunit.hrl").

-define(M, shigoto_board_action_controller).

action_test_() ->
    {foreach, fun setup/0, fun cleanup/1, [
        fun pause_calls_shigoto_and_patches/0,
        fun resume_calls_shigoto/0,
        fun retry_calls_shigoto_with_pool/0,
        fun cancel_calls_shigoto/0,
        fun bad_job_id_is_rejected/0,
        fun redrive_retries_single_job/0,
        fun redrive_all_retries_by_discarded_state/0,
        fun redrive_bad_job_id_is_rejected/0,
        fun unknown_queue_is_rejected/0,
        fun queue_name_is_percent_decoded/0,
        fun fanout_queue_is_accepted/0,
        fun job_id_must_be_a_positive_integer/0,
        fun unverified_request_never_reaches_shigoto/0
    ]}.

setup() ->
    application:set_env(shigoto_board, prefix, ~"/shigoto"),
    meck:new(shigoto, [non_strict]),
    meck:expect(shigoto, pause_queue, 1, ok),
    meck:expect(shigoto, resume_queue, 1, ok),
    meck:expect(shigoto, retry, 2, ok),
    meck:expect(shigoto, cancel, 2, ok),
    meck:expect(shigoto, retry_by, 2, {ok, 0}),
    meck:new(shigoto_config, [non_strict]),
    meck:expect(shigoto_config, pool, 0, my_pool),
    meck:expect(shigoto_config, queues, 0, [{~"default", 10}, {~"mailers", 5}]),
    meck:expect(shigoto_config, fanout_queues, 0, [{~"broadcast", 2, #{}}]),
    meck:expect(shigoto_config, encryption_keys, 0, []),
    meck:expect(shigoto_config, encryption_key, 0, undefined),
    meck:new(shigoto_dashboard, [non_strict]),
    meck:expect(shigoto_dashboard, queue_stats, 0, {ok, []}),
    meck:expect(shigoto_dashboard, search_jobs, 1, {ok, []}),
    ok.

cleanup(_) ->
    meck:unload([shigoto, shigoto_config, shigoto_dashboard]),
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

redrive_all_retries_by_discarded_state() ->
    {status, 200, _, _} = ?M:redrive_all(req(#{}, ~"")),
    ?assertEqual(my_pool, meck:capture(first, shigoto, retry_by, ['_', '_'], 1)),
    ?assertEqual(
        #{state => ~"discarded"}, meck:capture(first, shigoto, retry_by, ['_', '_'], 2)
    ).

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
            ~"default%00",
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
