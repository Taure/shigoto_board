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
        fun cross_site_post_changes_nothing/0
    ]}.

setup() ->
    application:set_env(shigoto_board, prefix, ~"/shigoto"),
    stunt:new(shigoto, [non_strict]),
    stunt:expect(shigoto, pause_queue, 1, ok),
    stunt:expect(shigoto, resume_queue, 1, ok),
    stunt:expect(shigoto, retry, 2, ok),
    stunt:expect(shigoto, cancel, 2, ok),
    stunt:expect(shigoto, retry_by, 2, {ok, 0}),
    stunt:new(shigoto_config, [non_strict]),
    stunt:expect(shigoto_config, pool, 0, my_pool),
    stunt:new(shigoto_dashboard, [non_strict]),
    stunt:expect(shigoto_dashboard, queue_stats, 0, {ok, []}),
    stunt:expect(shigoto_dashboard, search_jobs, 1, {ok, []}),
    ok.

cleanup(_) ->
    stunt:unload([shigoto, shigoto_config, shigoto_dashboard]),
    application:unset_env(shigoto_board, prefix).

req(Bindings, Qs) ->
    #{bindings => Bindings, qs => Qs}.

pause_calls_shigoto_and_patches() ->
    {status, 200, Headers, Body} = ?M:pause_queue(req(#{~"queue" => ~"default"}, ~"")),
    ?assertEqual(~"default", stunt:capture(first, shigoto, pause_queue, ['_'], 1)),
    ?assertMatch(#{~"content-type" := _}, Headers),
    ?assert(is_binary(Body)).

resume_calls_shigoto() ->
    {status, 200, _, _} = ?M:resume_queue(req(#{~"queue" => ~"mailers"}, ~"")),
    ?assertEqual(~"mailers", stunt:capture(first, shigoto, resume_queue, ['_'], 1)).

retry_calls_shigoto_with_pool() ->
    {status, 200, _, _} = ?M:retry(req(#{~"id" => ~"42"}, ~"state=retryable&page=1")),
    ?assertEqual(my_pool, stunt:capture(first, shigoto, retry, ['_', '_'], 1)),
    ?assertEqual(42, stunt:capture(first, shigoto, retry, ['_', '_'], 2)).

cancel_calls_shigoto() ->
    {status, 200, _, _} = ?M:cancel(req(#{~"id" => ~"7"}, ~"")),
    ?assertEqual(my_pool, stunt:capture(first, shigoto, cancel, ['_', '_'], 1)),
    ?assertEqual(7, stunt:capture(first, shigoto, cancel, ['_', '_'], 2)).

bad_job_id_is_rejected() ->
    ?assertEqual({status, 400}, ?M:retry(req(#{~"id" => ~"notanint"}, ~""))),
    ?assertEqual(0, stunt:num_calls(shigoto, retry, ['_', '_'])).

redrive_retries_single_job() ->
    {status, 200, _, _} = ?M:redrive(req(#{~"id" => ~"11"}, ~"")),
    ?assertEqual(my_pool, stunt:capture(first, shigoto, retry, ['_', '_'], 1)),
    ?assertEqual(11, stunt:capture(first, shigoto, retry, ['_', '_'], 2)).

redrive_all_retries_by_discarded_state() ->
    {status, 200, _, _} = ?M:redrive_all(req(#{}, ~"")),
    ?assertEqual(my_pool, stunt:capture(first, shigoto, retry_by, ['_', '_'], 1)),
    ?assertEqual(
        #{state => ~"discarded"}, stunt:capture(first, shigoto, retry_by, ['_', '_'], 2)
    ).

redrive_bad_job_id_is_rejected() ->
    ?assertEqual({status, 400}, ?M:redrive(req(#{~"id" => ~"nope"}, ~""))),
    ?assertEqual(0, stunt:num_calls(shigoto, retry, ['_', '_'])).

cross_site_post_changes_nothing() ->
    Req = #{
        bindings => #{~"id" => ~"42"}, qs => ~"", headers => #{~"sec-fetch-site" => ~"cross-site"}
    },
    ?assertEqual({status, 403}, ?M:retry(Req)),
    ?assertEqual({status, 403}, ?M:cancel(Req)),
    ?assertEqual({status, 403}, ?M:redrive(Req)),
    ?assertEqual({status, 403}, ?M:redrive_all(Req)),
    ?assertEqual({status, 403}, ?M:pause_queue(Req#{bindings => #{~"queue" => ~"default"}})),
    ?assertEqual({status, 403}, ?M:resume_queue(Req#{bindings => #{~"queue" => ~"default"}})),
    ?assertEqual(0, stunt:num_calls(shigoto, retry, ['_', '_'])),
    ?assertEqual(0, stunt:num_calls(shigoto, cancel, ['_', '_'])),
    ?assertEqual(0, stunt:num_calls(shigoto, retry_by, ['_', '_'])),
    ?assertEqual(0, stunt:num_calls(shigoto, pause_queue, ['_'])),
    ?assertEqual(0, stunt:num_calls(shigoto, resume_queue, ['_'])).
