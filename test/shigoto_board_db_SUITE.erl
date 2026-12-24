-module(shigoto_board_db_SUITE).
-behaviour(ct_suite).
-moduledoc """
The board over HTTP against Shigoto on PostgreSQL: every page, every live
stream and every action, with nothing mocked.

Needs the database of `docker-compose.yml`: `docker compose up -d --wait`. It
listens on port 5562, or on `SHIGOTO_BOARD_TEST_DB_PORT`.
""".

-include_lib("stdlib/include/assert.hrl").

-export([
    all/0,
    groups/0,
    init_per_suite/1,
    end_per_suite/1,
    init_per_group/2,
    end_per_group/2,
    init_per_testcase/2,
    end_per_testcase/2
]).
-export([
    every_page_shows_what_is_stored/1,
    every_stream_sends_its_page/1,
    a_queue_is_paused_and_resumed/1,
    a_job_is_cancelled_and_retried/1,
    a_discarded_job_is_redriven/1,
    redrive_all_is_asked_then_done/1,
    a_confirmation_redrives_its_jobs_once/1,
    a_job_discarded_among_those_asked_about_refuses_the_confirmation/1,
    what_shigoto_does_not_do_changes_nothing/1,
    a_database_that_is_gone_is_said_on_the_page/1,
    nothing_shigoto_encrypts_is_shown/1,
    an_encrypted_job_is_hidden_on_a_node_without_the_key/1
]).

-define(SERVER, shigoto_board_test_server).
-define(POOL, shigoto_board_db_pool).
-define(WORKER, shigoto_board_db_worker).
-define(QUEUE, ~"default").
-define(PAGES, [
    {~"overview", ~"/shigoto/"},
    {~"queues", ~"/shigoto/queues"},
    {~"workers", ~"/shigoto/workers"},
    {~"jobs", ~"/shigoto/jobs"},
    {~"batches", ~"/shigoto/batches"},
    {~"cron", ~"/shigoto/cron"},
    {~"failures", ~"/shigoto/failures"},
    {~"dlq", ~"/shigoto/dlq"}
]).
-define(SHIGOTO_ENV, [
    pool,
    queues,
    workers,
    poll_interval,
    rescue_interval,
    cron,
    encryption_key,
    encryption_write_format,
    propagator
]).

all() ->
    [{group, plain}, {group, encrypted}].

groups() ->
    [
        {plain, [], [
            every_page_shows_what_is_stored,
            every_stream_sends_its_page,
            a_queue_is_paused_and_resumed,
            a_job_is_cancelled_and_retried,
            a_discarded_job_is_redriven,
            redrive_all_is_asked_then_done,
            a_confirmation_redrives_its_jobs_once,
            a_job_discarded_among_those_asked_about_refuses_the_confirmation,
            what_shigoto_does_not_do_changes_nothing,
            a_database_that_is_gone_is_said_on_the_page
        ]},
        {encrypted, [], [
            nothing_shigoto_encrypts_is_shown,
            an_encrypted_job_is_hidden_on_a_node_without_the_key
        ]}
    ].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(telemetry),
    {ok, _} = start_pool(),
    case shigoto_migration:up(?POOL) of
        ok ->
            _ = application:load(shigoto),
            Config;
        NoDatabase ->
            ct:fail(
                "no database on port ~b (docker compose up -d --wait): ~p",
                [port(), NoDatabase]
            )
    end.

end_per_suite(_Config) ->
    _ = shigoto_migration:down(?POOL),
    ok.

init_per_group(Group, Config) ->
    [{shigoto_env, shigoto_env(Group)} | Config].

end_per_group(_Group, _Config) ->
    ok.

init_per_testcase(_TestCase, Config) ->
    ok = clean(),
    [
        application:set_env(shigoto, Key, Value)
     || {shigoto_env, Env} <- Config, is_list(Env), {Key, Value} <- Env, is_atom(Key)
    ],
    {ok, _} = application:ensure_all_started(shigoto),
    Server = ?SERVER:start([{prefix, ~"/shigoto"}, {auth, none}, {refresh_ms, 50}], real),
    [{server, Server} | Config].

end_per_testcase(_TestCase, Config) ->
    ok = ?SERVER:stop(server(Config)),
    _ = application:stop(shigoto),
    _ = application:stop(seki),
    [application:unset_env(shigoto, Key) || Key <- ?SHIGOTO_ENV],
    application:unset_env(?MODULE, carrier),
    {ok, _} = start_pool(),
    ok = clean().

shigoto_env(plain) ->
    [
        {pool, ?POOL},
        {queues, [{?QUEUE, 2}]},
        {workers, [?WORKER]},
        {poll_interval, 50},
        {rescue_interval, 600000},
        {cron, [{~"yearly_tidy", ~"0 0 1 1 *", ?WORKER, #{~"do" => ~"ok"}}]}
    ];
shigoto_env(encrypted) ->
    shigoto_env(plain) ++
        [
            {encryption_key, binary:copy(<<7>>, 32)},
            {encryption_write_format, v2},
            {propagator, shigoto_board_db_propagator}
        ].

%%----------------------------------------------------------------------
%% Reading
%%----------------------------------------------------------------------

every_page_shows_what_is_stored(Config) ->
    Server = server(Config),
    #{parked := Parked, discarded := Discarded, stale := Stale, batch := Batch} = stored(~"shown"),
    Bodies = #{Page => page(Server, Path) || {Page, Path} <- ?PAGES},
    Worker = atom_to_binary(?WORKER),
    Expected = #{
        ~"overview" => [~"default", Worker],
        ~"queues" => [~"default", ~">Pause</button>"],
        ~"workers" => [Worker],
        ~"jobs" => [
            cell(Parked), cell(Discarded), Worker, ~"shown-args", ~"shown-meta", ~"blue, shown-tag"
        ],
        ~"batches" => [cell(Batch), Worker],
        ~"cron" => [~"yearly_tidy", ~"0 0 1 1 *", Worker],
        ~"failures" => [cell(Stale), Worker],
        ~"dlq" => [cell(Discarded), ~"shown-error", ~">Redrive</button>"]
    },
    [
        ?assertEqual({Page, Text, true}, {Page, Text, has(maps:get(Page, Bodies), Text)})
     || Page := Texts <- Expected, Text <- Texts
    ],
    Filtered = page(Server, ~"/shigoto/jobs?state=discarded&queue=default"),
    ?assert(has(Filtered, cell(Discarded))),
    ?assertNot(has(Filtered, cell(Parked))),
    ?assertNot(has(page(Server, ~"/shigoto/jobs?page=2"), cell(Parked))).

every_stream_sends_its_page(Config) ->
    Server = server(Config),
    #{parked := Parked, discarded := Discarded, stale := Stale, batch := Batch} = stored(~"shown"),
    Expected = #{
        ~"overview" => ~"default",
        ~"queues" => ~"default",
        ~"workers" => atom_to_binary(?WORKER),
        ~"jobs" => cell(Parked),
        ~"batches" => cell(Batch),
        ~"failures" => cell(Stale),
        ~"dlq" => cell(Discarded)
    },
    [
        begin
            Frame = frame(Server, Page),
            ?assertEqual({Page, true}, {Page, has(Frame, ~"event: datastar-patch-elements")}),
            ?assertEqual({Page, true}, {Page, has(Frame, ~"data: selector #page")}),
            ?assertEqual({Page, Text, true}, {Page, Text, has(Frame, Text)})
        end
     || Page := Text <- Expected
    ].

%%----------------------------------------------------------------------
%% Acting
%%----------------------------------------------------------------------

a_queue_is_paused_and_resumed(Config) ->
    Server = server(Config),
    _ = parked(#{~"do" => ~"ok"}),
    Paused = acted(Server, ~"/shigoto/queues/default/pause"),
    ?assertEqual([?QUEUE], shigoto:paused_queues()),
    ?assert(has(Paused, ~">paused</span>")),
    ?assert(has(page(Server, ~"/shigoto/queues"), ~">Resume</button>")),
    Resumed = acted(Server, ~"/shigoto/queues/default/resume"),
    ?assertEqual([], shigoto:paused_queues()),
    ?assert(has(Resumed, ~">active</span>")).

a_job_is_cancelled_and_retried(Config) ->
    Server = server(Config),
    Id = parked(#{~"do" => ~"ok"}),
    Path = fun(Action) -> [~"/shigoto/jobs/", integer_to_binary(Id), ~"/", Action] end,
    ?assert(has(page(Server, ~"/shigoto/jobs"), iolist_to_binary(Path(~"cancel")))),
    Cancelled = acted(Server, Path(~"cancel")),
    ?assertEqual(~"cancelled", state(Id)),
    ?assert(has(Cancelled, iolist_to_binary(Path(~"retry")))),
    _ = acted(Server, Path(~"retry")),
    ok = await(Id, [~"completed"]).

a_discarded_job_is_redriven(Config) ->
    Server = server(Config),
    Id = discarded(#{~"do" => ~"ok"}),
    Path = iolist_to_binary([~"/shigoto/dlq/", integer_to_binary(Id), ~"/redrive"]),
    ?assert(has(page(Server, ~"/shigoto/dlq"), Path)),
    Redriven = acted(Server, Path),
    ok = await(Id, [~"completed"]),
    ?assertNot(has(Redriven, ~"Could not")).

redrive_all_is_asked_then_done(Config) ->
    Server = server(Config),
    Ids = [discarded(#{~"do" => ~"ok"}) || _ <- [1, 2, 3]],
    Kept = parked(#{~"do" => ~"ok"}),
    Asked = acted(Server, ~"/shigoto/dlq/redrive-all"),
    ?assert(has(Asked, ~"Redrive 3 discarded jobs?")),
    ?assertEqual([~"discarded", ~"discarded", ~"discarded"], [state(Id) || Id <- Ids]),
    Done = acted(Server, confirmation(Asked)),
    [ok = await(Id, [~"completed"]) || Id <- Ids],
    ?assert(has(Done, ~"Redrove 3 discarded jobs.")),
    ?assertEqual(~"available", state(Kept)).

a_confirmation_redrives_its_jobs_once(Config) ->
    Server = server(Config),
    Ids = [discarded(#{~"do" => ~"ok"}) || _ <- [1, 2, 3]],
    Confirmation = confirmation(acted(Server, ~"/shigoto/dlq/redrive-all")),
    Newer = discarded(#{~"do" => ~"ok"}),
    ?assert(has(acted(Server, Confirmation), ~"Redrove 3 discarded jobs.")),
    [ok = await(Id, [~"completed"]) || Id <- Ids],
    ?assertEqual(~"discarded", state(Newer)),
    [discard(Id) || Id <- Ids],
    ?assert(has(acted(Server, Confirmation), ~"That confirmation was already used.")),
    %% What a node that has not seen the confirmation makes of it.
    true = ets:delete_all_objects(shigoto_board_confirm),
    ?assert(has(acted(Server, Confirmation), ~"Nothing was redriven: the discarded jobs are not")),
    ?assertEqual(
        [~"discarded", ~"discarded", ~"discarded", ~"discarded"],
        [state(Id) || Id <- [Newer | Ids]]
    ).

a_job_discarded_among_those_asked_about_refuses_the_confirmation(Config) ->
    Server = server(Config),
    First = discarded(#{~"do" => ~"ok"}),
    Between = parked(#{~"do" => ~"ok"}),
    Last = discarded(#{~"do" => ~"ok"}),
    Asked = acted(Server, ~"/shigoto/dlq/redrive-all"),
    ?assert(has(Asked, ~"Redrive 2 discarded jobs?")),
    discard(Between),
    ?assert(
        has(acted(Server, confirmation(Asked)), ~"Nothing was redriven: the discarded jobs are not")
    ),
    ?assertEqual(
        [~"discarded", ~"discarded", ~"discarded"], [state(Id) || Id <- [First, Between, Last]]
    ).

what_shigoto_does_not_do_changes_nothing(Config) ->
    Server = server(Config),
    Parked = parked(#{~"do" => ~"ok"}),
    Due = column(Parked, scheduled_at),
    Completed = inserted(#{worker => ?WORKER, args => #{~"do" => ~"ok"}}),
    ok = await(Completed, [~"completed"]),
    [
        ?assertEqual({Action, 404}, {Action, ?SERVER:status(posted(Server, Path))})
     || Action <- [~"pause", ~"resume"],
        Path <- [[~"/shigoto/queues/no_such_queue/", Action]]
    ],
    %% Shigoto answers `ok` to a retry or a cancel it has nothing to do for.
    _ = [
        acted(Server, [~"/shigoto/", Path])
     || Path <- [
            [~"jobs/", integer_to_binary(Parked), ~"/retry"],
            [~"dlq/", integer_to_binary(Parked), ~"/redrive"],
            [~"jobs/", integer_to_binary(Completed), ~"/cancel"],
            [~"jobs/", integer_to_binary(Completed), ~"/retry"],
            ~"jobs/999999999/cancel",
            ~"jobs/999999999/retry"
        ]
    ],
    ?assertEqual({~"available", Due}, {state(Parked), column(Parked, scheduled_at)}),
    ?assertEqual(~"completed", state(Completed)),
    ?assertEqual([], shigoto:paused_queues()).

a_database_that_is_gone_is_said_on_the_page(Config) ->
    Server = server(Config),
    _ = parked(#{~"do" => ~"ok"}),
    ok = minato:stop_pool(?POOL),
    [
        begin
            Body = page(Server, Path),
            ?assertEqual({Page, true}, {Page, has(Body, ~"could not be read from Shigoto")}),
            ?assertEqual({Page, false}, {Page, has(Body, ~"<table>")})
        end
     || {Page, Path} <- ?PAGES, Page =/= ~"cron"
    ].

%%----------------------------------------------------------------------
%% With an encryption key
%%----------------------------------------------------------------------

nothing_shigoto_encrypts_is_shown(Config) ->
    Server = server(Config),
    Canary = <<"CANARY", (binary:encode_hex(crypto:strong_rand_bytes(8)))/binary>>,
    application:set_env(?MODULE, carrier, <<Canary/binary, "-carrier">>),
    #{parked := Parked, discarded := Discarded, parent := Parent, child := Child} =
        Stored = stored(Canary),
    %% The plaintext is there to be shown: Shigoto decrypts what the board asks for.
    {ok, Read} = shigoto_dashboard:search_jobs(#{}),
    Readable = iolist_to_binary(io_lib:format(~"~0p", [Read])),
    [
        ?assertEqual({Part, true}, {Part, has(Readable, <<Canary/binary, Part/binary>>)})
     || Part <- [~"-args", ~"-meta", ~"-result", ~"-carrier"]
    ],
    ?assert(has(Readable, ~"_shigoto_carrier")),
    ?assert(has(Readable, ~"_shigoto_deps")),
    [
        ?assertMatch({Column, <<"\"enc:v2:", _/binary>>}, {Column, column(Parked, Column)})
     || Column <- [args, meta]
    ],
    Ids = [integer_to_binary(Id) || Id <- [Parked, Discarded, Parent, Child]],
    Jobs = [[~"/shigoto/jobs?state=", State] || State <- [~"", ~"available", ~"discarded"]],
    Pages = [page(Server, Path) || Path <- [Path || {_Page, Path} <- ?PAGES] ++ Jobs],
    Frames = [frame(Server, Page) || {Page, _Path} <- ?PAGES, Page =/= ~"cron"],
    Asked = acted(Server, ~"/shigoto/dlq/redrive-all"),
    Answers = [
        Asked
        | [
            acted(Server, Path)
         || Path <- [
                ~"/shigoto/queues/default/pause",
                ~"/shigoto/queues/default/resume",
                [~"/shigoto/jobs/", integer_to_binary(Parked), ~"/cancel"],
                [~"/shigoto/jobs/", integer_to_binary(Parked), ~"/retry"],
                [~"/shigoto/dlq/", integer_to_binary(Discarded), ~"/redrive"]
            ]
        ]
    ],
    ?assertEqual({11, 7, 6}, {length(Pages), length(Frames), length(Answers)}),
    ok = clear_of(Pages, 1, Canary),
    ok = clear_of(Frames, 101, Canary),
    ok = clear_of(Answers, 201, Canary),
    %% The rows were on those pages, with what stands in for their values.
    [JobsPage, JobsFrame] = [page(Server, ~"/shigoto/jobs"), frame(Server, ~"jobs")],
    [
        ?assertEqual({Id, true, true}, {Id, has(JobsPage, cell(Id)), has(JobsFrame, cell(Id))})
     || Id <- Ids
    ],
    ?assert(has(JobsPage, ~"[encrypted]")),
    ?assert(has(JobsPage, ~"[redacted]")),
    ?assert(has(page(Server, ~"/shigoto/dlq"), ~"[redacted]")),
    ?assertEqual(4, map_size(maps:with([parked, discarded, parent, child], Stored))).

%% The jobs were stored and run by a node that has the key. The node that
%% serves the board has none: it cannot open args and meta, and it must not
%% show the tags and the error text that are stored beside them in the clear.
an_encrypted_job_is_hidden_on_a_node_without_the_key(Config) ->
    Server = server(Config),
    Canary = <<"CANARY", (binary:encode_hex(crypto:strong_rand_bytes(8)))/binary>>,
    #{parked := Parked, discarded := Discarded} = stored(Canary),
    %% Shigoto keeps values out of the error text it writes while it has a
    %% key. A row that failed before the key was set has them.
    #{} = shigoto_db:query(
        ?POOL,
        ~"""
        UPDATE shigoto_jobs
        SET errors = jsonb_build_array(jsonb_build_object('attempt', 1, 'error', $2::text))
        WHERE id = $1
        """,
        [Discarded, <<"{error,<<\"", Canary/binary, "-error\">>}">>]
    ),
    [application:unset_env(shigoto, Key) || Key <- [encryption_key, encryption_write_format]],
    ?assertNot(shigoto_crypto:is_enabled()),
    {ok, Read} = shigoto_dashboard:search_jobs(#{}),
    Stored = iolist_to_binary(io_lib:format(~"~0p", [Read])),
    [
        ?assertEqual({Part, true}, {Part, has(Stored, <<Canary/binary, Part/binary>>)})
     || Part <- [~"-tag", ~"-error"]
    ],
    ?assert(has(Stored, ~"enc:v2:")),
    Jobs = [[~"/shigoto/jobs?state=", State] || State <- [~"", ~"available", ~"discarded"]],
    Pages = [page(Server, Path) || Path <- [Path || {_Page, Path} <- ?PAGES] ++ Jobs],
    Frames = [frame(Server, Page) || {Page, _Path} <- ?PAGES, Page =/= ~"cron"],
    Answers = [acted(Server, ~"/shigoto/dlq/redrive-all")],
    ?assertEqual({11, 7, 1}, {length(Pages), length(Frames), length(Answers)}),
    ok = clear_of(Pages, 1, Canary),
    ok = clear_of(Frames, 101, Canary),
    ok = clear_of(Answers, 201, Canary),
    JobsPage = page(Server, ~"/shigoto/jobs"),
    [
        ?assertEqual({Id, true}, {Id, has(JobsPage, cell(integer_to_binary(Id)))})
     || Id <- [Parked, Discarded]
    ],
    ?assert(has(JobsPage, ~"[encrypted]")),
    ?assert(has(JobsPage, ~"[redacted]")),
    ?assertNot(has(JobsPage, ~"blue, ")),
    ?assert(has(page(Server, ~"/shigoto/dlq"), ~"[redacted]")).

%%----------------------------------------------------------------------
%% Helpers
%%----------------------------------------------------------------------

%% Nothing the board sent holds the canary, a key of Shigoto's own or ciphertext.
-spec clear_of([binary()], pos_integer(), binary()) -> ok.
clear_of([], _N, _Canary) ->
    ok;
clear_of([Body | Rest], N, Canary) ->
    ?assertEqual({N, nomatch}, {N, binary:match(Body, Canary)}),
    ?assertEqual({N, nomatch}, {N, binary:match(Body, ~"_shigoto")}),
    ?assertEqual({N, nomatch}, {N, binary:match(Body, ~"enc:v")}),
    clear_of(Rest, N + 1, Canary).

%% One job of every kind the pages show, each value marked with `Mark`.
-spec stored(binary()) -> #{atom() => integer()}.
stored(Mark) ->
    Value = fun(Part) -> <<Mark/binary, "-", Part/binary>> end,
    Parked = parked(#{~"do" => ~"ok", ~"note" => Value(~"args")}, #{
        meta => #{~"note" => Value(~"meta")}, tags => [~"blue", Value(~"tag")]
    }),
    Discarded = inserted(#{
        worker => ?WORKER,
        args => #{~"do" => ~"fail", ~"value" => Value(~"error")},
        max_attempts => 1
    }),
    Parent = inserted(#{
        worker => ?WORKER, args => #{~"do" => ~"result", ~"value" => Value(~"result")}
    }),
    ok = await(Discarded, [~"discarded"]),
    ok = await(Parent, [~"completed"]),
    Child = parked(#{~"do" => ~"ok", ~"note" => Value(~"args")}, #{depends_on => [Parent]}),
    Stale = parked(#{~"do" => ~"ok", ~"note" => Value(~"args")}),
    #{} = shigoto_db:query(
        ?POOL,
        ~"""
        UPDATE shigoto_jobs SET state = 'executing', attempt = 1,
          attempted_at = now() - interval '2 hours', heartbeat_at = now() - interval '2 hours'
        WHERE id = $1
        """,
        [Stale]
    ),
    {ok, #{id := Batch}} = shigoto:new_batch(#{
        callback_worker => ?WORKER,
        callback_args => #{~"do" => ~"ok", ~"note" => Value(~"args")}
    }),
    true = is_integer(Batch),
    #{
        parked => Parked,
        discarded => Discarded,
        parent => Parent,
        child => Child,
        stale => Stale,
        batch => Batch
    }.

-spec parked(map()) -> integer().
parked(Args) ->
    parked(Args, #{}).

-spec parked(map(), map()) -> integer().
parked(Args, Params) ->
    inserted(Params#{worker => ?WORKER, args => Args, scheduled_at => seconds_from_now(3600)}).

%% A job Shigoto gave up on, as it stores one.
-spec discarded(map()) -> integer().
discarded(Args) ->
    Id = parked(Args),
    ok = discard(Id),
    Id.

-spec discard(integer()) -> ok.
discard(Id) ->
    #{} = shigoto_db:query(
        ?POOL,
        ~"""
        UPDATE shigoto_jobs
        SET state = 'discarded', discarded_at = now(), attempt = GREATEST(attempt, max_attempts)
        WHERE id = $1
        """,
        [Id]
    ),
    ok.

%% The path the confirm button of a "Redrive all" question posts to.
-spec confirmation(binary()) -> binary().
confirmation(Asked) ->
    {match, [<<Escaped/binary>>]} = re:run(
        Asked, ~"data-board-action=\"(/shigoto/dlq/redrive-all\\?confirm=[^\"]*)\"", [
            {capture, [1], binary}
        ]
    ),
    binary:replace(Escaped, ~"&amp;", ~"&", [global]).

-spec inserted(map()) -> integer().
inserted(Params) ->
    case shigoto:insert(Params) of
        {ok, #{id := Id}} when is_integer(Id) -> Id;
        Other -> ct:fail({not_inserted, Params, Other})
    end.

-spec state(integer()) -> term().
state(Id) ->
    column(Id, state).

-spec column(integer(), atom()) -> term().
column(Id, Column) ->
    case shigoto_db:query(?POOL, ~"SELECT * FROM shigoto_jobs WHERE id = $1", [Id]) of
        #{rows := [Row]} when is_map(Row) -> maps:get(Column, Row);
        Other -> ct:fail({no_row, Id, Other})
    end.

-spec await(integer(), [binary()]) -> ok.
await(Id, States) ->
    await(Id, States, 400).

-spec await(integer(), [binary()], non_neg_integer()) -> ok.
await(Id, States, 0) ->
    ct:fail({never_reached, States, Id, state(Id)});
await(Id, States, Tries) ->
    case lists:member(state(Id), States) of
        true ->
            ok;
        false ->
            timer:sleep(25),
            await(Id, States, Tries - 1)
    end.

-spec page(?SERVER:server(), iodata()) -> binary().
page(Server, Path) ->
    Response = ?SERVER:request(Server, [~"GET ", Path, ~" HTTP/1.1"]),
    ?assertEqual({Path, 200}, {Path, ?SERVER:status(Response)}),
    ?SERVER:body(Response).

%% The answer to an action: the notice and the page as it is afterwards.
-spec acted(?SERVER:server(), iodata()) -> binary().
acted(Server, Path) ->
    Response = posted(Server, Path),
    ?assertEqual({Path, 200}, {Path, ?SERVER:status(Response)}),
    ?SERVER:body(Response).

-spec posted(?SERVER:server(), iodata()) -> ?SERVER:response().
posted(Server, Path) ->
    Token = binary:copy(~"t", 43),
    ?SERVER:request(Server, [~"POST ", Path, ~" HTTP/1.1"], [
        {~"cookie", <<"shigoto_board_csrf=", Token/binary>>},
        {~"x-csrf-token", Token},
        {~"sec-fetch-site", ~"same-origin"},
        {~"content-length", ~"0"}
    ]).

%% What a live stream sends first.
-spec frame(?SERVER:server(), binary()) -> binary().
frame(Server, Page) ->
    Socket = ?SERVER:open(Server, [
        ~"GET /shigoto/sse/", Page, ~" HTTP/1.1\r\nhost: board.test\r\n\r\n"
    ]),
    {_Open, Bytes} = ?SERVER:read(Socket, 500),
    ok = gen_tcp:close(Socket),
    ?assertMatch({Page, <<"HTTP/1.1 200", _/binary>>}, {Page, Bytes}),
    Bytes.

-spec cell(integer() | binary()) -> binary().
cell(Id) when is_integer(Id) ->
    cell(integer_to_binary(Id));
cell(Id) ->
    <<"<td class=\"mono\">", Id/binary, "</td>">>.

-spec has(binary(), binary()) -> boolean().
has(Body, Text) ->
    binary:match(Body, Text) =/= nomatch.

-spec server([{atom(), term()}]) -> ?SERVER:server().
server(Config) ->
    case proplists:get_value(server, Config) of
        #{port := Port, env := Env, level := Level, shigoto := real} when
            is_integer(Port), is_list(Env)
        ->
            #{
                port => Port,
                env => [Key || Key <- Env, is_atom(Key)],
                level => Level,
                shigoto => real
            };
        Other ->
            ct:fail({no_server, Other})
    end.

-spec start_pool() -> {ok, pid()} | {error, term()}.
start_pool() ->
    shigoto_db:start_pool(?POOL, #{
        host => "localhost",
        port => port(),
        database => "shigoto_test",
        user => "postgres",
        password => "root",
        pool_size => 5
    }).

-spec port() -> integer().
port() ->
    list_to_integer(os:getenv("SHIGOTO_BOARD_TEST_DB_PORT", "5562")).

-spec clean() -> ok.
clean() ->
    _ = shigoto_db:query(?POOL, ~"DELETE FROM shigoto_jobs", []),
    _ = shigoto_db:query(?POOL, ~"DELETE FROM shigoto_jobs_archive", []),
    _ = shigoto_db:query(?POOL, ~"DELETE FROM shigoto_batches", []),
    ok.

-spec seconds_from_now(integer()) -> calendar:datetime().
seconds_from_now(Seconds) ->
    calendar:gregorian_seconds_to_datetime(
        calendar:datetime_to_gregorian_seconds(calendar:universal_time()) + Seconds
    ).
