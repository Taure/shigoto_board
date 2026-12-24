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
        fun one_client_has_its_own_cap/0,
        fun a_frame_is_sent_when_the_last_one_was_acked/0,
        fun a_view_nobody_waits_for_is_not_rendered/0,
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
    stunt:new(shigoto_dashboard, [non_strict, no_link]),
    stunt:expect(shigoto_dashboard, queue_stats, 0, {ok, [#{queue => ~"default"}]}),
    stunt:expect(shigoto_dashboard, worker_stats, 0, {ok, []}),
    stunt:expect(shigoto_dashboard, search_jobs, 1, {ok, []}),
    {ok, Pid} = ?POLLER:start_link(),
    true = unlink(Pid),
    Pid.

stop_poller(Pid) ->
    ok = gen_server:stop(Pid),
    stunt:unload(shigoto_dashboard),
    [
        application:unset_env(shigoto_board, Key)
     || Key <- [prefix, refresh_ms, max_streams, max_streams_per_client]
    ],
    ok.

one_client_has_its_own_cap() ->
    ?assertEqual(10, shigoto_board:max_streams_per_client()),
    application:set_env(shigoto_board, max_streams_per_client, 2),
    Alice = {key, ~"alice"},
    View = {queues, undefined, operator},
    [First, _Second] = [viewer(View, #{client => Alice}) || _ <- [1, 2]],
    ?assertEqual({error, too_many_streams}, ?POLLER:subscribe(View, Alice)),
    ?assertEqual({error, too_many_streams}, ?POLLER:subscribe({workers, undefined, viewer}, Alice)),
    _ = [
        viewer(View, #{client => Other})
     || Other <- [{key, ~"bob"}, {peer, {192, 0, 2, 1}}, {peer, {192, 0, 2, 2}}, unknown, unknown]
    ],
    ?assertEqual({error, too_many_streams}, ?POLLER:subscribe(View, unknown)),
    ?assertEqual(7, ?POLLER:stream_count()),
    exit(First, kill),
    ok = wait_until(fun() -> ?POLLER:stream_count() =:= 6 end),
    application:set_env(shigoto_board, max_streams_per_client, 0),
    ?assertEqual({error, too_many_streams}, ?POLLER:subscribe(View, {key, ~"carol"})),
    application:set_env(shigoto_board, max_streams_per_client, 2),
    ?assertMatch({ok, _}, ?POLLER:subscribe(View, Alice)),
    [
        begin
            application:set_env(shigoto_board, max_streams_per_client, Invalid),
            ?assertEqual({Invalid, 10}, {Invalid, shigoto_board:max_streams_per_client()})
        end
     || Invalid <- [-1, all, infinity, 2.5, ~"3"]
    ].

a_frame_is_sent_when_the_last_one_was_acked() ->
    Slow = viewer({queues, undefined, operator}, #{ack => false}),
    Quick = viewer({queues, undefined, operator}),
    [
        begin
            ?POLLER ! tick,
            ?assert(is_binary(frame_from(Quick)))
        end
     || _ <- lists:seq(1, 5)
    ],
    ?assertEqual(5, ?POLLER:stream_count() + 3),
    ?assertEqual(1, length(frames_of(Slow))),
    Slow ! ack,
    ?assertEqual(1, length(frames_of(Slow))),
    ?POLLER ! tick,
    ?assert(is_binary(frame_from(Quick))),
    ?assertEqual(2, length(frames_of(Slow))),
    ?POLLER ! tick,
    ?assert(is_binary(frame_from(Quick))),
    ?assertEqual(2, length(frames_of(Slow))).

a_view_nobody_waits_for_is_not_rendered() ->
    [First | _] = Slow = [viewer({queues, undefined, operator}, #{ack => false}) || _ <- [1, 2, 3]],
    ?POLLER ! tick,
    ?POLLER ! tick,
    ?POLLER ! tick,
    ?assertEqual(3, ?POLLER:stream_count()),
    ?assertEqual([1, 1, 1], [length(frames_of(Viewer)) || Viewer <- Slow]),
    ?assertEqual(1, stunt:num_calls(shigoto_dashboard, queue_stats, [])),
    First ! ack,
    ?assertEqual(1, length(frames_of(First))),
    ?POLLER ! tick,
    ?assertEqual(3, ?POLLER:stream_count()),
    ?assertEqual([2, 1, 1], [length(frames_of(Viewer)) || Viewer <- Slow]),
    ?assertEqual(2, stunt:num_calls(shigoto_dashboard, queue_stats, [])).

one_render_per_view_whatever_the_audience() ->
    Viewers = [viewer({queues, undefined, operator}) || _ <- lists:seq(1, 8)],
    ?POLLER ! tick,
    [Frame | _] = Frames = [frame_from(Viewer) || Viewer <- Viewers],
    ?assertEqual(1, stunt:num_calls(shigoto_dashboard, queue_stats, [])),
    ?assertEqual([Frame], lists:usort(Frames)),
    ?assertNotEqual(nomatch, binary:match(Frame, ~"datastar-patch-elements")),
    ?assertNotEqual(nomatch, binary:match(Frame, ~"selector #page")),
    ?POLLER ! tick,
    _ = [frame_from(Viewer) || Viewer <- Viewers],
    ?assertEqual(2, stunt:num_calls(shigoto_dashboard, queue_stats, [])).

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
    ?assertEqual(2, stunt:num_calls(shigoto_dashboard, search_jobs, '_')),
    ?assertEqual(1, stunt:num_calls(shigoto_dashboard, queue_stats, [])).

subscriptions_are_capped() ->
    application:set_env(shigoto_board, max_streams, 3),
    _ = [viewer({queues, undefined, operator}) || _ <- lists:seq(1, 3)],
    ?assertEqual(
        {error, too_many_streams}, ?POLLER:subscribe({queues, undefined, operator}, {key, self()})
    ),
    ?assertEqual(
        {error, too_many_streams}, ?POLLER:subscribe({workers, undefined, operator}, {key, self()})
    ),
    ?assertEqual(3, ?POLLER:stream_count()),
    application:set_env(shigoto_board, max_streams, 0),
    ?assertEqual(
        {error, too_many_streams}, ?POLLER:subscribe({queues, undefined, operator}, {key, self()})
    ).

a_slot_is_freed_when_the_subscriber_exits() ->
    application:set_env(shigoto_board, max_streams, 1),
    Viewer = viewer({queues, undefined, operator}),
    ?assertEqual(
        {error, too_many_streams}, ?POLLER:subscribe({queues, undefined, operator}, {key, self()})
    ),
    exit(Viewer, kill),
    ok = wait_until(fun() -> ?POLLER:stream_count() =:= 0 end),
    ?assertMatch({ok, _}, ?POLLER:subscribe({queues, undefined, operator}, {key, self()})).

subscribing_twice_takes_one_slot() ->
    application:set_env(shigoto_board, max_streams, 1),
    {ok, Poller} = ?POLLER:subscribe({queues, undefined, operator}, {key, self()}),
    ?assertEqual({ok, Poller}, ?POLLER:subscribe({workers, undefined, operator}, {key, self()})),
    ?assertEqual(Poller, whereis(?POLLER)),
    ?assertEqual(1, ?POLLER:stream_count()).

nothing_is_rendered_without_subscribers() ->
    Viewer = viewer({queues, undefined, operator}),
    exit(Viewer, kill),
    ok = wait_until(fun() -> ?POLLER:stream_count() =:= 0 end),
    ?POLLER ! tick,
    ?assertEqual(0, ?POLLER:stream_count()),
    ?assertEqual(0, stunt:num_calls(shigoto_dashboard, queue_stats, [])).

a_failing_view_does_not_stop_the_others() ->
    #{level := Level} = logger:get_primary_config(),
    ok = logger:set_primary_config(level, critical),
    stunt:expect(shigoto_dashboard, queue_stats, fun() -> exit(no_pool) end),
    Broken = viewer({queues, undefined, operator}),
    Working = viewer({workers, undefined, operator}),
    ?POLLER ! tick,
    ?assert(is_binary(frame_from(Working))),
    ?POLLER ! tick,
    ?assert(is_binary(frame_from(Working))),
    ?assertEqual(2, ?POLLER:stream_count()),
    ?assertEqual([], frames_of(Broken)),
    stunt:expect(shigoto_dashboard, queue_stats, 0, {ok, []}),
    ?POLLER ! tick,
    ?assert(is_binary(frame_from(Broken))),
    ok = logger:set_primary_config(level, Level).

ticks_follow_the_refresh_interval() ->
    application:set_env(shigoto_board, refresh_ms, 20),
    Viewer = viewer({queues, undefined, operator}),
    ?assert(is_binary(frame_from(Viewer))),
    ?assert(is_binary(frame_from(Viewer))).

unavailable_without_a_poller_test() ->
    ?assertEqual(
        {error, unavailable}, ?POLLER:subscribe({queues, undefined, operator}, {key, self()})
    ).

%% A process that subscribes and keeps every frame for the test to collect.
%% It acks a frame when it has it, unless told to wait for `ack`.
viewer(View) ->
    viewer(View, #{}).

viewer(View, Options) ->
    Test = self(),
    Pid = spawn(fun() ->
        Client = maps:get(client, Options, {key, self()}),
        Test ! {subscribed, self(), ?POLLER:subscribe(View, Client)},
        collect([], [], maps:get(ack, Options, true))
    end),
    receive
        {subscribed, Pid, {ok, _Poller}} -> Pid
    after 2000 -> error(viewer_did_not_subscribe)
    end.

collect(Frames, Kept, Acks) ->
    receive
        {shigoto_board_frame, Frame} ->
            Acks andalso ?POLLER:ack(),
            collect([Frame | Frames], [Frame | Kept], Acks);
        ack ->
            ok = ?POLLER:ack(),
            collect(Frames, Kept, Acks);
        {next, From} when Frames =/= [] ->
            From ! {frame, self(), lists:last(Frames)},
            collect(lists:droplast(Frames), Kept, Acks);
        {all, From} ->
            From ! {frames, self(), lists:reverse(Kept)},
            collect(Frames, Kept, Acks)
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
                {"a page beyond the last has no stream", fun() -> last_page(Server) end},
                {"the page asks the browser to reconnect", fun() -> reconnects(Server) end}
            ]
        end}.

lifetime(Server) ->
    Started = erlang:monotonic_time(millisecond),
    Socket = stream(Server, ~"/shigoto/sse/queues"),
    {ended, Bytes} = until_ended(Socket, 10000),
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

last_page(Server) ->
    [
        ?assertEqual(
            {Qs, Status},
            {Qs,
                ?SERVER:status(
                    ?SERVER:request(Server, [~"GET /shigoto/", Path, ~"?", Qs, ~" HTTP/1.1"])
                )}
        )
     || Path <- [~"sse/jobs", ~"jobs"],
        {Qs, Status} <- [
            {~"page=401", 400},
            {~"queue=%ZZ", 400},
            {~"worker=%", 400},
            {~"state=available&page=100000", 400},
            {~"page=9999999999999999999999", 400}
        ]
    ],
    ?assertEqual(
        200, ?SERVER:status(?SERVER:request(Server, ~"GET /shigoto/jobs?page=400 HTTP/1.1"))
    ),
    ?assertEqual(0, ?POLLER:stream_count()).

clients_test_() ->
    {setup,
        fun() ->
            ?SERVER:start([
                {prefix, ~"/shigoto"},
                {auth, {shigoto_board_test_auth, by_role}},
                {refresh_ms, 30},
                {max_streams_per_client, 1},
                {test_logins, [
                    {~"olive", ~"pw", operator},
                    {~"vera", ~"pw", viewer},
                    {~"aud", ~"pw", auditor},
                    {~"pat", ~"pw", pauser}
                ]}
            ])
        end,
        fun ?SERVER:stop/1, fun(Server) ->
            [{"streams are counted per client", fun() -> per_client(Server) end}]
        end}.

%% The fixture names olive and vera as clients of their own; aud and pat get
%% no auth data, so they are the address they both connect from.
per_client(Server) ->
    Open = [stream(Server, ~"/shigoto/sse/queues", User) || User <- [~"olive", ~"vera", ~"aud"]],
    ok = wait_until(fun() -> ?POLLER:stream_count() =:= 3 end),
    [
        begin
            Refused = ?SERVER:request(Server, ~"GET /shigoto/sse/workers HTTP/1.1", [
                {~"authorization", basic(User)}
            ]),
            ?assertEqual({User, 503}, {User, ?SERVER:status(Refused)}),
            ?assertEqual(~"5", ?SERVER:header(~"retry-after", Refused))
        end
     || User <- [~"olive", ~"vera", ~"aud", ~"pat"]
    ],
    ?assertEqual(3, ?POLLER:stream_count()),
    [ok = gen_tcp:close(Socket) || Socket <- Open],
    ok = wait_until(fun() -> ?POLLER:stream_count() =:= 0 end),
    Again = stream(Server, ~"/shigoto/sse/queues", ~"pat"),
    ok = wait_until(fun() -> ?POLLER:stream_count() =:= 1 end),
    ok = gen_tcp:close(Again),
    ok = wait_until(fun() -> ?POLLER:stream_count() =:= 0 end).

%% ---------------------------------------------------------------------------
%% a stream that stays open is asked about again
%% ---------------------------------------------------------------------------

-define(LOGINS, [{~"olive", ~"pw", operator}, {~"vera", ~"pw", viewer}, {~"aud", ~"pw", auditor}]).

asked_again_test_() ->
    {foreach,
        fun() ->
            ?SERVER:start([
                {prefix, ~"/shigoto"},
                {auth, {shigoto_board_test_auth, by_role}},
                {refresh_ms, 30},
                {test_logins, ?LOGINS},
                {test_hook_fails_for, none}
            ])
        end,
        fun ?SERVER:stop/1, [
            fun(Server) ->
                {"a stream ends after an action when its user may no longer view",
                    {timeout, 30, fun() ->
                        ends_after_an_action(Server, fun() ->
                            application:set_env(
                                shigoto_board, test_logins, lists:keydelete(~"vera", 1, ?LOGINS)
                            )
                        end)
                    end}}
            end,
            fun(Server) ->
                {"a stream ends when the hook raises",
                    {timeout, 30, fun() ->
                        ends_after_an_action(Server, fun() ->
                            application:set_env(
                                shigoto_board, test_hook_fails_for, basic(~"vera")
                            )
                        end)
                    end}}
            end,
            fun(Server) ->
                {"a stream ends when its user may now act, to be opened again with the buttons",
                    {timeout, 30, fun() -> a_changed_role_ends_the_stream(Server) end}}
            end,
            fun(Server) ->
                {"a stream of someone who may still view stays open",
                    {timeout, 30, fun() -> stays_open_after_an_action(Server) end}}
            end,
            fun(Server) ->
                {"a stream is asked about again at an interval",
                    {timeout, 30, fun() -> asked_at_an_interval(Server) end}}
            end
        ]}.

%% vera's stream is open when `Revoke` takes her right to view away. Nothing
%% tells the board, until someone acts.
ends_after_an_action(Server, Revoke) ->
    Stream = stream(Server, ~"/shigoto/sse/queues", ~"vera"),
    {open, First} = until_ended(Stream, 300),
    ?assertNotEqual(nomatch, binary:match(First, ~"datastar-patch-elements")),
    Revoke(),
    {open, _Frames} = until_ended(Stream, 300),
    ?assertEqual(200, ?SERVER:status(acted(Server, ~"olive"))),
    ?assertMatch({ended, _}, until_ended(Stream, 10000)),
    ok = gen_tcp:close(Stream),
    ok = wait_until(fun() -> ?POLLER:stream_count() =:= 0 end).

a_changed_role_ends_the_stream(Server) ->
    Stream = stream(Server, ~"/shigoto/sse/queues", ~"vera"),
    {open, _First} = until_ended(Stream, 300),
    application:set_env(shigoto_board, test_logins, [
        {~"vera", ~"pw", operator} | lists:keydelete(~"vera", 1, ?LOGINS)
    ]),
    ?assertEqual(200, ?SERVER:status(acted(Server, ~"olive"))),
    ?assertMatch({ended, _}, until_ended(Stream, 10000)),
    ok = gen_tcp:close(Stream).

stays_open_after_an_action(Server) ->
    Streams = [stream(Server, ~"/shigoto/sse/queues", User) || User <- [~"vera", ~"aud"]],
    [{open, _} = until_ended(Stream, 200) || Stream <- Streams],
    ?assertEqual(200, ?SERVER:status(acted(Server, ~"olive"))),
    [
        begin
            {open, Frames} = until_ended(Stream, 400),
            ?assertNotEqual(nomatch, binary:match(Frames, ~"datastar-patch-elements"))
        end
     || Stream <- Streams
    ],
    [ok = gen_tcp:close(Stream) || Stream <- Streams].

asked_at_an_interval(Server) ->
    ?assertEqual(30000, shigoto_board_sse:ask_again_ms()),
    stunt:new(shigoto_board_sse, [passthrough, no_link]),
    try
        stunt:expect(shigoto_board_sse, ask_again_ms, 0, 100),
        Stream = stream(Server, ~"/shigoto/sse/queues", ~"aud"),
        {open, _First} = until_ended(Stream, 300),
        application:set_env(shigoto_board, test_logins, []),
        ?assertMatch({ended, _}, until_ended(Stream, 10000)),
        ok = gen_tcp:close(Stream)
    after
        stunt:unload(shigoto_board_sse)
    end.

acted(Server, User) ->
    Token = binary:copy(~"t", 43),
    ?SERVER:request(Server, ~"POST /shigoto/queues/default/pause HTTP/1.1", [
        {~"authorization", basic(User)},
        {~"cookie", <<"shigoto_board_csrf=", Token/binary>>},
        {~"x-csrf-token", Token},
        {~"sec-fetch-site", ~"same-origin"},
        {~"content-length", ~"0"}
    ]).

%% What the socket delivers until the response ends, with its last chunk or
%% the connection, for at most `Cap` ms.
until_ended(Socket, Cap) ->
    until_ended(Socket, erlang:monotonic_time(millisecond) + Cap, <<>>).

until_ended(Socket, Deadline, Read) ->
    Left = Deadline - erlang:monotonic_time(millisecond),
    case binary:longest_common_suffix([Read, ~"0\r\n\r\n"]) of
        5 ->
            {ended, Read};
        _ when Left =< 0 ->
            {open, Read};
        _ ->
            case gen_tcp:recv(Socket, 0, Left) of
                {ok, Data} when is_binary(Data) ->
                    until_ended(Socket, Deadline, <<Read/binary, Data/binary>>);
                {error, timeout} ->
                    {open, Read};
                _Closed ->
                    {ended, Read}
            end
    end.

stream(Server, Path, User) ->
    ?SERVER:open(Server, [
        ~"GET ",
        Path,
        ~" HTTP/1.1\r\nhost: board.test\r\nauthorization: ",
        basic(User),
        ~"\r\n\r\n"
    ]).

basic(User) ->
    <<"Basic ", (base64:encode(<<User/binary, ":pw">>))/binary>>.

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
