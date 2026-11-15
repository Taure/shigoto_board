-module(shigoto_board_sse_tests).
-include_lib("eunit/include/eunit.hrl").

-define(POLLER, shigoto_board_poller).
-define(SERVER, shigoto_board_test_server).

%% ---------------------------------------------------------------------------
%% the poller
%% ---------------------------------------------------------------------------

poller_test_() ->
    {foreach, fun start_poller/0, fun stop_poller/1, [
        fun one_render_per_view_whatever_the_audience/0,
        fun each_view_is_rendered_separately/0,
        fun subscriptions_are_capped/0,
        fun a_slot_is_freed_when_the_subscriber_exits/0,
        fun subscribing_twice_takes_one_slot/0,
        fun nothing_is_rendered_without_subscribers/0,
        fun a_failing_view_does_not_stop_the_others/0,
        fun ticks_follow_the_refresh_interval/0
    ]}.

%% The refresh interval is far away, so a pass only runs when a test sends
%% `tick` itself.
start_poller() ->
    application:set_env(shigoto_board, prefix, ~"/shigoto"),
    application:set_env(shigoto_board, refresh_ms, 600000),
    application:set_env(shigoto_board, max_streams, 10),
    meck:new(shigoto_dashboard, [non_strict, no_link]),
    meck:expect(shigoto_dashboard, queue_stats, 0, {ok, [#{queue => ~"default"}]}),
    meck:expect(shigoto_dashboard, worker_stats, 0, {ok, []}),
    meck:expect(shigoto_dashboard, search_jobs, 1, {ok, []}),
    {ok, Pid} = ?POLLER:start_link(),
    true = unlink(Pid),
    Pid.

stop_poller(Pid) ->
    ok = gen_server:stop(Pid),
    meck:unload(shigoto_dashboard),
    [
        application:unset_env(shigoto_board, Key)
     || Key <- [prefix, refresh_ms, max_streams]
    ],
    ok.

one_render_per_view_whatever_the_audience() ->
    Viewers = [viewer({queues, undefined, operator}) || _ <- lists:seq(1, 8)],
    ?POLLER ! tick,
    [Frame | _] = Frames = [frame_from(Viewer) || Viewer <- Viewers],
    ?assertEqual(1, meck:num_calls(shigoto_dashboard, queue_stats, [])),
    ?assertEqual([Frame], lists:usort(Frames)),
    ?assertNotEqual(nomatch, binary:match(Frame, ~"datastar-patch-elements")),
    ?assertNotEqual(nomatch, binary:match(Frame, ~"selector #page")),
    ?POLLER ! tick,
    _ = [frame_from(Viewer) || Viewer <- Viewers],
    ?assertEqual(2, meck:num_calls(shigoto_dashboard, queue_stats, [])).

each_view_is_rendered_separately() ->
    Available = #{filter_state => ~"available", page => 1},
    Discarded = #{filter_state => ~"discarded", page => 1},
    Viewers = [
        viewer({jobs, Available, operator}),
        viewer({jobs, Available, operator}),
        viewer({jobs, Discarded, operator}),
        viewer({queues, undefined, operator})
    ],
    ?POLLER ! tick,
    _ = [frame_from(Viewer) || Viewer <- Viewers],
    ?assertEqual(2, meck:num_calls(shigoto_dashboard, search_jobs, '_')),
    ?assertEqual(1, meck:num_calls(shigoto_dashboard, queue_stats, [])).

subscriptions_are_capped() ->
    application:set_env(shigoto_board, max_streams, 3),
    _ = [viewer({queues, undefined, operator}) || _ <- lists:seq(1, 3)],
    ?assertEqual({error, too_many_streams}, ?POLLER:subscribe({queues, undefined, operator})),
    ?assertEqual({error, too_many_streams}, ?POLLER:subscribe({workers, undefined, operator})),
    ?assertEqual(3, ?POLLER:stream_count()),
    application:set_env(shigoto_board, max_streams, 0),
    ?assertEqual({error, too_many_streams}, ?POLLER:subscribe({queues, undefined, operator})).

a_slot_is_freed_when_the_subscriber_exits() ->
    application:set_env(shigoto_board, max_streams, 1),
    Viewer = viewer({queues, undefined, operator}),
    ?assertEqual({error, too_many_streams}, ?POLLER:subscribe({queues, undefined, operator})),
    exit(Viewer, kill),
    ok = wait_until(fun() -> ?POLLER:stream_count() =:= 0 end),
    ?assertMatch({ok, _}, ?POLLER:subscribe({queues, undefined, operator})).

subscribing_twice_takes_one_slot() ->
    application:set_env(shigoto_board, max_streams, 1),
    {ok, Poller} = ?POLLER:subscribe({queues, undefined, operator}),
    ?assertEqual({ok, Poller}, ?POLLER:subscribe({workers, undefined, operator})),
    ?assertEqual(Poller, whereis(?POLLER)),
    ?assertEqual(1, ?POLLER:stream_count()).

nothing_is_rendered_without_subscribers() ->
    Viewer = viewer({queues, undefined, operator}),
    exit(Viewer, kill),
    ok = wait_until(fun() -> ?POLLER:stream_count() =:= 0 end),
    ?POLLER ! tick,
    ?assertEqual(0, ?POLLER:stream_count()),
    ?assertEqual(0, meck:num_calls(shigoto_dashboard, queue_stats, [])).

a_failing_view_does_not_stop_the_others() ->
    #{level := Level} = logger:get_primary_config(),
    ok = logger:set_primary_config(level, critical),
    meck:expect(shigoto_dashboard, queue_stats, 0, fun() -> exit(no_pool) end),
    Broken = viewer({queues, undefined, operator}),
    Working = viewer({workers, undefined, operator}),
    ?POLLER ! tick,
    ?assert(is_binary(frame_from(Working))),
    ?POLLER ! tick,
    ?assert(is_binary(frame_from(Working))),
    ?assertEqual([], frames_of(Broken)),
    meck:expect(shigoto_dashboard, queue_stats, 0, {ok, []}),
    ?POLLER ! tick,
    ?assert(is_binary(frame_from(Broken))),
    ok = logger:set_primary_config(level, Level).

ticks_follow_the_refresh_interval() ->
    application:set_env(shigoto_board, refresh_ms, 20),
    Viewer = viewer({queues, undefined, operator}),
    ?assert(is_binary(frame_from(Viewer))),
    ?assert(is_binary(frame_from(Viewer))).

unavailable_without_a_poller_test() ->
    ?assertEqual({error, unavailable}, ?POLLER:subscribe({queues, undefined, operator})).

%% A process that subscribes and keeps every frame for the test to collect.
viewer(View) ->
    Test = self(),
    Pid = spawn(fun() ->
        Test ! {subscribed, self(), ?POLLER:subscribe(View)},
        collect([])
    end),
    receive
        {subscribed, Pid, {ok, _Poller}} -> Pid
    after 2000 -> error(viewer_did_not_subscribe)
    end.

collect(Frames) ->
    receive
        {shigoto_board_frame, Frame} ->
            collect([Frame | Frames]);
        {next, From} when Frames =/= [] ->
            From ! {frame, self(), lists:last(Frames)},
            collect(lists:droplast(Frames));
        {all, From} ->
            From ! {frames, self(), lists:reverse(Frames)},
            collect(Frames)
    end.

frame_from(Viewer) ->
    Viewer ! {next, self()},
    receive
        {frame, Viewer, Frame} -> Frame
    after 2000 -> error(no_frame)
    end.

frames_of(Viewer) ->
    Viewer ! {all, self()},
    receive
        {frames, Viewer, Frames} -> Frames
    after 2000 -> error(no_reply)
    end.

%% ---------------------------------------------------------------------------
%% over HTTP
%% ---------------------------------------------------------------------------

stream_test_() ->
    {setup,
        fun() ->
            ?SERVER:start([
                {prefix, ~"/shigoto"},
                {auth, none},
                {refresh_ms, 30},
                {max_streams, 2},
                {stream_lifetime_ms, 400}
            ])
        end,
        fun ?SERVER:stop/1, fun(Server) ->
            [
                {"a stream ends by itself after its lifetime", fun() -> lifetime(Server) end},
                {"streams beyond the limit are refused", fun() -> limit(Server) end},
                {"a closed stream frees its slot", fun() -> disconnect(Server) end},
                {"only live pages have a stream", fun() -> pages(Server) end},
                {"the page asks the browser to reconnect", fun() -> reconnects(Server) end}
            ]
        end}.

lifetime(Server) ->
    Started = erlang:monotonic_time(millisecond),
    Socket = stream(Server, ~"/shigoto/sse/queues"),
    {_State, Bytes} = ?SERVER:read(Socket, 1500),
    ok = gen_tcp:close(Socket),
    ?assertMatch(<<"HTTP/1.1 200", _/binary>>, Bytes),
    ?assertNotEqual(nomatch, binary:match(Bytes, ~"datastar-patch-elements")),
    ?assertEqual(~"\r\n0\r\n\r\n", binary:part(Bytes, byte_size(Bytes), -7)),
    ok = wait_until(fun() -> ?POLLER:stream_count() =:= 0 end),
    ?assert(erlang:monotonic_time(millisecond) - Started >= 400).

limit(Server) ->
    First = stream(Server, ~"/shigoto/sse/queues"),
    Second = stream(Server, ~"/shigoto/sse/jobs?state=available"),
    ok = wait_until(fun() -> ?POLLER:stream_count() =:= 2 end),
    Refused = ?SERVER:request(Server, ~"GET /shigoto/sse/workers HTTP/1.1"),
    ?assertEqual(503, ?SERVER:status(Refused)),
    ?assertEqual(~"5", ?SERVER:header(~"retry-after", Refused)),
    ?assertEqual(200, ?SERVER:status(?SERVER:request(Server, ~"GET /shigoto/queues HTTP/1.1"))),
    ok = gen_tcp:close(First),
    ok = gen_tcp:close(Second),
    ok = wait_until(fun() -> ?POLLER:stream_count() =:= 0 end).

disconnect(Server) ->
    Socket = stream(Server, ~"/shigoto/sse/dlq"),
    ok = wait_until(fun() -> ?POLLER:stream_count() =:= 1 end),
    ok = gen_tcp:close(Socket),
    ok = wait_until(fun() -> ?POLLER:stream_count() =:= 0 end),
    Again = stream(Server, ~"/shigoto/sse/dlq"),
    {open, Bytes} = ?SERVER:read(Again, 200),
    ok = gen_tcp:close(Again),
    ?assertMatch(<<"HTTP/1.1 200", _/binary>>, Bytes),
    ok = wait_until(fun() -> ?POLLER:stream_count() =:= 0 end).

pages(Server) ->
    [
        ?assertEqual(
            {Page, 404},
            {Page,
                ?SERVER:status(
                    ?SERVER:request(Server, [~"GET /shigoto/sse/", Page, ~" HTTP/1.1"])
                )}
        )
     || Page <- [~"cron", ~"nope", ~"Queues", ~"queues%00", ~"overview/x"]
    ],
    ?assertEqual(0, ?POLLER:stream_count()).

reconnects(Server) ->
    Body = ?SERVER:body(?SERVER:request(Server, ~"GET /shigoto/queues HTTP/1.1")),
    ?assertNotEqual(
        nomatch,
        binary:match(
            Body,
            ~"data-init=\"@get(el.dataset.boardStream, {retry: 'always', retryInterval: 3000})\""
        )
    ).

stream(Server, Path) ->
    ?SERVER:open(Server, [~"GET ", Path, ~" HTTP/1.1\r\nhost: board.test\r\n\r\n"]).

wait_until(Condition) ->
    wait_until(Condition, 100).

wait_until(_Condition, 0) ->
    timeout;
wait_until(Condition, Attempts) ->
    case Condition() of
        true ->
            ok;
        false ->
            timer:sleep(20),
            wait_until(Condition, Attempts - 1)
    end.
