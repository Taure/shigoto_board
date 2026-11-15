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
        fun a_control_character_in_a_queue_name_is_refused/0,
        fun a_control_character_in_the_query_string_is_refused/0,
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
     || {Action, Req} <- actions()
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
    meck:expect(shigoto, retry_by, 2, Refused),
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
    {status, 200, _, Body} = ?M:redrive_all(req(#{}, ~"")),
    ?assertNotEqual(nomatch, binary:match(Body, ~"Could not redrive the discarded jobs: ")),
    [
        ?assertEqual({Leaked, nomatch}, {Leaked, binary:match(Body, Leaked)})
     || Leaked <- [~"4111", ~"Failing row", ~"violates", ~"shigoto_jobs_check"]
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
                {Action, [<<"<div class=\"alert alert-red\">Could not ", _/binary>>]},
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

actions() ->
    [
        {pause_queue, req(#{~"queue" => ~"default"}, ~"")},
        {resume_queue, req(#{~"queue" => ~"default"}, ~"")},
        {retry, req(#{~"id" => ~"42"}, ~"")},
        {cancel, req(#{~"id" => ~"7"}, ~"")},
        {redrive, req(#{~"id" => ~"11"}, ~"")},
        {redrive_all, req(#{}, ~"")}
    ].

%% What the response patches into the notice region, one entry per patch.
notices({status, 200, _Headers, Body}) ->
    [
        binary:part(Region, 0, byte_size(Region) - byte_size(~"</div>"))
     || Event <- binary:split(Body, ~"\n\n", [global, trim_all]),
        <<"data: elements <div id=\"notice\">", Region/binary>> <-
            binary:split(Event, ~"\n", [global])
    ].
