-module(shigoto_board_framing_tests).
-moduledoc """
Sends every live view and every action response through an SSE reader, with
values that hold line breaks in every field a row, a filter or a reason can
carry, and checks what a browser would receive: the board's own
`datastar-patch-elements` events, whole, and nothing else.
""".
-include_lib("eunit/include/eunit.hrl").

-define(POLLER, shigoto_board_poller).
-define(SERVER, shigoto_board_test_server).
-define(SSE, shigoto_board_test_sse).
-define(ACTIONS, shigoto_board_action_controller).
-define(ELEMENTS, ~"datastar-patch-elements").
-define(VIEWS, [overview, queues, workers, jobs, batches, failures, dlq]).

%% ---------------------------------------------------------------------------
%% the frames the poller sends
%% ---------------------------------------------------------------------------

live_view_test_() ->
    {setup, fun start/0, fun stop/1, fun(_) ->
        [
            {timeout, 120, fun() ->
                [a_view_is_one_whole_event(Page, Text) || Text <- ?SSE:texts()]
            end}
         || Page <- ?VIEWS
        ]
    end}.

a_view_is_one_whole_event(Page, Text) ->
    rows_hold(Text),
    Filters = filters(Page, Text),
    Viewer = viewer({Page, Filters, operator}),
    ?POLLER ! tick,
    Frame = frame_from(Viewer),
    exit(Viewer, kill),
    Inner = iolist_to_binary(shigoto_board_page_controller:page_inner(Page, Filters)),
    ?assertEqual({Page, Text, nomatch}, {Page, Text, binary:match(Frame, ~"\r")}),
    ?assertEqual(
        {Page, Text, [
            #{
                type => ?ELEMENTS,
                id => ~"",
                retry => undefined,
                fields => #{
                    ~"selector" => ~"#page",
                    ~"mode" => ~"inner",
                    ~"elements" => ?SSE:as_received(Inner)
                }
            }
        ]},
        {Page, Text, received(Frame)}
    ).

line_breaks_in_a_value_test_() ->
    {setup, fun start/0, fun stop/1, fun(_) ->
        {"a value with CR, CRLF and LF is data of one event and keeps its line breaks", fun() ->
            rows_hold(~"a\rb\r\nc\nd"),
            Viewer = viewer({workers, undefined, operator}),
            ?POLLER ! tick,
            Frame = frame_from(Viewer),
            exit(Viewer, kill),
            ?assertMatch([#{type := ?ELEMENTS, id := ~"", retry := undefined}], received(Frame)),
            [#{fields := Fields}] = received(Frame),
            ?assertEqual([~"elements", ~"mode", ~"selector"], lists:sort(maps:keys(Fields))),
            ?assertMatch(
                {_, _}, binary:match(maps:get(~"elements", Fields), ~"a&#13;b&#13;&#10;c&#10;d")
            )
        end}
    end}.

%% ---------------------------------------------------------------------------
%% the response to an action
%% ---------------------------------------------------------------------------

action_test_() ->
    {setup, fun start/0, fun stop/1, fun(_) ->
        [
            {timeout, 120, fun() ->
                [an_action_answers_its_two_events(Action, Req, Text) || Text <- ?SSE:texts()]
            end}
         || {Action, Req} <- actions()
        ]
    end}.

an_action_answers_its_two_events(Action, Req0, Text) ->
    rows_hold(Text),
    Req = confirmed(Action, Req0),
    {status, 200, _Headers, Body} = ?ACTIONS:Action(Req),
    ?assertEqual({Action, Text, nomatch}, {Action, Text, binary:match(Body, ~"\r")}),
    ?assertMatch(
        {Action, Text, [
            #{type := ?ELEMENTS, id := ~"", retry := undefined, fields := Notice},
            #{
                type := ?ELEMENTS,
                id := ~"",
                retry := undefined,
                fields := #{~"selector" := ~"#page", ~"mode" := ~"inner", ~"elements" := _}
            }
        ]} when map_size(Notice) =:= 1 andalso is_map_key(~"elements", Notice),
        {Action, Text, received(Body)}
    ),
    [#{fields := #{~"elements" := NoticeHtml}}, #{fields := Page}] = received(Body),
    ?assertEqual(3, map_size(Page)),
    ?assertMatch(
        <<"<div id=\"notice\"><div class=\"alert alert-red\">", Did:10/binary, _/binary>> when
            Did =:= ~"Could not " orelse (Action =:= redrive_all andalso Did =:= ~"Redrove 0 "),
        NoticeHtml
    ),
    ?assertEqual(nomatch, binary:match(NoticeHtml, ~"\n")).

actions() ->
    [
        {pause_queue, action_req(#{~"queue" => ~"default"})},
        {resume_queue, action_req(#{~"queue" => ~"default"})},
        {retry, action_req(#{~"id" => ~"42"})},
        {cancel, action_req(#{~"id" => ~"7"})},
        {redrive, action_req(#{~"id" => ~"11"})},
        {redrive_all, action_req(#{})}
    ].

%% "Redrive all" acts on the confirmation its question hands out, once.
confirmed(redrive_all, Req) ->
    {status, 200, _Headers, Asked} = ?ACTIONS:redrive_all(Req#{qs := ~""}),
    {match, [<<Url/binary>>]} = re:run(Asked, ~"data-board-action=\"[^\"?]*\\?([^\"]*)\"", [
        {capture, [1], binary}
    ]),
    Req#{qs := binary:replace(Url, ~"&amp;", ~"&", [global])};
confirmed(_Action, Req) ->
    Req.

a_question_is_two_whole_events_test_() ->
    {setup, fun start/0, fun stop/1, fun(_) ->
        {timeout, 120, fun() ->
            [
                begin
                    rows_hold(Text),
                    {status, 200, _Headers, Body} = ?ACTIONS:redrive_all(action_req(#{})),
                    ?assertEqual({Text, nomatch}, {Text, binary:match(Body, ~"\r")}),
                    [#{fields := Notice}, #{fields := Page}] = received(Body),
                    ?assertMatch(
                        {Text, [
                            {
                                ~"elements",
                                <<"<div id=\"notice\"><div class=\"alert alert-blue\">Redrive ",
                                    _/binary>>
                            }
                        ]},
                        {Text, maps:to_list(Notice)}
                    ),
                    ?assertEqual(nomatch, binary:match(maps:get(~"elements", Notice), ~"\n")),
                    ?assertMatch(#{~"selector" := ~"#page", ~"mode" := ~"inner"}, Page),
                    ?assertEqual(3, map_size(Page))
                end
             || Text <- ?SSE:texts()
            ]
        end}
    end}.

action_req(Bindings) ->
    Token = binary:copy(~"t", 43),
    #{
        bindings => Bindings,
        qs => ~"state=retryable&page=2",
        headers => #{
            ~"host" => ~"board.test",
            ~"sec-fetch-site" => ~"same-origin",
            ~"cookie" => <<"shigoto_board_csrf=", Token/binary>>,
            ~"x-csrf-token" => Token
        }
    }.

%% ---------------------------------------------------------------------------
%% over HTTP
%% ---------------------------------------------------------------------------

http_test_() ->
    {setup, fun() -> ?SERVER:start([{prefix, ~"/shigoto"}, {auth, none}, {refresh_ms, 30}]) end,
        fun ?SERVER:stop/1, fun(Server) ->
            [
                {"a control character in the query string is refused", fun() ->
                    control_characters_are_refused(Server)
                end},
                {"a control character in a queue name is refused", fun() ->
                    control_character_in_a_queue_name(Server)
                end},
                {"a filter that reads like an SSE field stays inside its event", fun() ->
                    field_like_filter(Server)
                end}
            ]
        end}.

control_characters_are_refused(Server) ->
    Queries =
        [
            <<Name/binary, "=", Before/binary, Byte/binary, After/binary>>
         || Name <- [~"queue", ~"worker", ~"state", ~"page", ~"sort", ~"q"],
            Byte <- [~"%0D", ~"%0A", ~"%0D%0A", ~"%00", ~"%09", ~"%1B", ~"%1F", ~"%7F"],
            {Before, After} <- [{~"", ~""}, {~"x", ~"y"}]
        ] ++ [~"que%0Due=x", ~"%0A", ~"queue=ok&other=%0D", ~"queue=ok&%7F"],
    [
        begin
            ?assertEqual({Query, 400}, {Query, status(Server, [~"GET /shigoto/jobs?", Query])}),
            ?assertEqual(
                {Query, 400}, {Query, status(Server, [~"GET /shigoto/sse/jobs?", Query])}
            ),
            ?assertEqual(
                {Query, 400}, {Query, status(Server, [~"POST /shigoto/jobs/7/retry?", Query])}
            ),
            ?assertEqual(
                {Query, 400}, {Query, status(Server, [~"POST /shigoto/jobs/7/cancel?", Query])}
            )
        end
     || Query <- Queries
    ],
    ?assertEqual(0, stunt:num_calls(shigoto_dashboard, search_jobs, '_')),
    ?assertEqual(0, stunt:num_calls(shigoto, retry, '_')),
    ?assertEqual(0, stunt:num_calls(shigoto, cancel, '_')),
    ?assertEqual(0, ?POLLER:stream_count()).

control_character_in_a_queue_name(Server) ->
    [
        ?assertEqual(
            {Name, Verb, 400},
            {Name, Verb, status(Server, [~"POST /shigoto/queues/", Name, ~"/", Verb])}
        )
     || Name <- [~"default%0D", ~"%0Adefault", ~"de%00fault", ~"default%7F", ~"%0D%0A"],
        Verb <- [~"pause", ~"resume"]
    ],
    ?assertEqual(0, stunt:num_calls(shigoto, pause_queue, '_')),
    ?assertEqual(0, stunt:num_calls(shigoto, resume_queue, '_')).

field_like_filter(Server) ->
    Query = ~"queue=event%3A%20datastar-patch-signals&worker=data%3A%20signals%20%7B%7D",
    ?assertEqual(200, status(Server, [~"GET /shigoto/jobs?", Query])),
    Socket = ?SERVER:open(Server, [
        ~"GET /shigoto/sse/jobs?", Query, ~" HTTP/1.1\r\nhost: board.test\r\n\r\n"
    ]),
    {open, Bytes} = ?SERVER:read(Socket, 300),
    ok = gen_tcp:close(Socket),
    [_Head, Chunked] = binary:split(Bytes, ~"\r\n\r\n"),
    Events = received(?SSE:unchunked(Chunked)),
    ?assertMatch([_ | _], Events),
    [
        ?assertMatch(
            #{
                type := ?ELEMENTS,
                fields := #{~"selector" := ~"#page", ~"mode" := ~"inner", ~"elements" := _}
            } when map_size(Fields) =:= 3,
            Event
        )
     || #{fields := Fields} = Event <- Events
    ].

status(Server, Line) ->
    Token = binary:copy(~"t", 43),
    ?SERVER:status(
        ?SERVER:request(Server, [Line, ~" HTTP/1.1"], [
            {~"cookie", <<"shigoto_board_csrf=", Token/binary>>},
            {~"x-csrf-token", Token},
            {~"sec-fetch-site", ~"same-origin"},
            {~"content-length", ~"0"}
        ])
    ).

%% ---------------------------------------------------------------------------
%% fixtures
%% ---------------------------------------------------------------------------

start() ->
    application:set_env(shigoto_board, prefix, ~"/shigoto"),
    application:set_env(shigoto_board, refresh_ms, 600000),
    application:set_env(shigoto_board, max_streams, 10),
    #{level := Level} = logger:get_primary_config(),
    ok = logger:set_primary_config(level, critical),
    [
        ok = stunt:new(Mod, [non_strict, no_link])
     || Mod <- [shigoto, shigoto_config, shigoto_dashboard]
    ],
    stunt:expect(shigoto_config, pool, 0, test_pool),
    stunt:expect(shigoto_config, queues, 0, [{~"default", 10}]),
    stunt:expect(shigoto_config, fanout_queues, 0, []),
    stunt:expect(shigoto_config, encryption_keys, 0, []),
    stunt:expect(shigoto_config, encryption_key, 0, undefined),
    stunt:expect(shigoto_config, cron_entries, fun() -> [{text(), text(), text(), #{}}] end),
    stunt:expect(shigoto, pause_queue, fun(_Queue) -> failed() end),
    stunt:expect(shigoto, resume_queue, fun(_Queue) -> failed() end),
    stunt:expect(shigoto, retry, fun(_Pool, _Id) -> failed() end),
    stunt:expect(shigoto, cancel, fun(_Pool, _Id) -> failed() end),
    stunt:expect(shigoto_dashboard, job_counts, fun() -> {ok, counts(text())} end),
    stunt:expect(shigoto_dashboard, queue_stats, fun() ->
        {ok, [(counts(text()))#{queue => text(), other => 2, is_paused => text()}]}
    end),
    stunt:expect(shigoto_dashboard, worker_stats, fun() ->
        {ok, [(counts(text()))#{worker => text(), total => text()}]}
    end),
    stunt:expect(shigoto_dashboard, batch_stats, fun() -> {ok, [batch(text())]} end),
    stunt:expect(shigoto_dashboard, stale_jobs, fun() -> {ok, [job(text(), ~"executing")]} end),
    stunt:expect(shigoto_dashboard, search_jobs, fun(_Filters) -> {ok, jobs(text())} end),
    ok = shigoto_board_confirm:new_table(),
    {ok, Poller} = ?POLLER:start_link(),
    true = unlink(Poller),
    {Poller, Level}.

stop({Poller, Level}) ->
    ok = gen_server:stop(Poller),
    true = ets:delete(shigoto_board_confirm),
    stunt:unload([shigoto, shigoto_config, shigoto_dashboard]),
    [
        application:unset_env(shigoto_board, Key)
     || Key <- [prefix, refresh_ms, max_streams, framing_test_text]
    ],
    ok = logger:set_primary_config(level, Level).

%% The mocks read the text from the application env, so a case changes one
%% value and not twelve expectations.
rows_hold(Text) ->
    application:set_env(shigoto_board, framing_test_text, Text).

text() ->
    {ok, Text} = application:get_env(shigoto_board, framing_test_text),
    Text.

failed() ->
    {error, binary_to_atom(text())}.

counts(Text) ->
    #{
        available => Text,
        executing => Text,
        retryable => Text,
        completed => Text,
        discarded => Text,
        cancelled => Text
    }.

batch(Text) ->
    #{
        id => Text,
        callback_worker => Text,
        state => Text,
        total_jobs => 4,
        completed_jobs => 1,
        discarded_jobs => 1
    }.

jobs(Text) ->
    [
        job(Text, State)
     || State <- [~"available", ~"executing", ~"retryable", ~"discarded", ~"cancelled", Text]
    ] ++
        [
            (job(Text, ~"discarded"))#{
                args => #{Text => Text},
                meta => #{Text => [Text]},
                tags => Text,
                errors => Text
            },
            (job(Text, ~"retryable"))#{args => Text, meta => Text}
        ].

job(Text, State) ->
    #{
        id => 7,
        worker => Text,
        queue => Text,
        state => State,
        node => Text,
        attempt => Text,
        max_attempts => Text,
        progress => Text,
        inserted_at => Text,
        scheduled_at => Text,
        attempted_at => Text,
        completed_at => Text,
        discarded_at => Text,
        heartbeat_at => Text,
        args => iolist_to_binary(json:encode(#{Text => Text})),
        meta => iolist_to_binary(json:encode(#{Text => [Text]})),
        tags => [Text, Text],
        errors => [
            #{~"attempt" => Text, ~"error" => Text},
            #{attempt => 2, error => Text},
            #{~"attempt" => 3, ~"error" => Text, ~"snoozed" => Text},
            Text
        ]
    }.

filters(jobs, Text) ->
    #{filter_state => Text, filter_queue => Text, filter_worker => Text, page => 2};
filters(_Page, _Text) ->
    undefined.

viewer(View) ->
    Test = self(),
    Pid = spawn(fun() ->
        Test ! {subscribed, self(), ?POLLER:subscribe(View, {key, self()})},
        receive
            {shigoto_board_frame, Frame} -> Test ! {frame, self(), Frame}
        end,
        receive
            stop -> ok
        end
    end),
    receive
        {subscribed, Pid, {ok, _Poller}} -> Pid
    after 2000 -> error(viewer_did_not_subscribe)
    end.

frame_from(Viewer) ->
    receive
        {frame, Viewer, Frame} -> Frame
    after 5000 -> error(no_frame)
    end.

received(Stream) ->
    [
        Event#{fields => ?SSE:fields(Data)}
     || #{data := Data} = Event0 <- ?SSE:events(Stream),
        Event <- [maps:remove(data, Event0)]
    ].
