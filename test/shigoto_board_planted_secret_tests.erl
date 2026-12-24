-module(shigoto_board_planted_secret_tests).
-moduledoc """
Plants a marker secret in generated jobs, under keys the default list masks
and in the text forms the board recognises, and checks that no page, live
frame or action response holds it.

The jobs are random. A failure names the seed of its run, and `seed/0` reads
`SHIGOTO_BOARD_TEST_SEED` to run it again.
""".
-include_lib("eunit/include/eunit.hrl").

-define(POLLER, shigoto_board_poller).
-define(ACTIONS, shigoto_board_action_controller).
-define(PAGES, shigoto_board_page_controller).
-define(MARKER, ~"Zq9PLANTEDxW4").
-define(JOBS, 250).
-define(VIEWS, [jobs, failures, dlq]).

a_planted_secret_is_never_shown_test_() ->
    {setup, fun start/0, fun stop/1, fun(_) ->
        {timeout, 600, fun() ->
            Seed = seed(),
            _ = rand:seed(exsss, Seed),
            [shown_nowhere(Seed, N, job(N)) || N <- lists:seq(1, ?JOBS)]
        end}
    end}.

seed() ->
    case os:getenv("SHIGOTO_BOARD_TEST_SEED") of
        false -> erlang:system_time(microsecond);
        Seed -> list_to_integer(Seed)
    end.

shown_nowhere(Seed, N, Job) ->
    application:set_env(shigoto_board, planted_secret_test_job, Job),
    Filters = #{page => 1},
    Shown =
        [
            {{html, jobs}, shigoto_board_html:jobs_html([Job], Filters)},
            {{html, dlq}, shigoto_board_html:dlq_html([Job])}
        ] ++
            [
                {{page, Page, Role}, ?PAGES:page_inner(Page, Filters, Role)}
             || Page <- ?VIEWS, Role <- [operator, viewer]
            ] ++
            [{{frame, Page}, frame({Page, Filters, operator})} || Page <- ?VIEWS] ++
            [
                {{action, Action}, answer(?ACTIONS:Action(action_req(Bindings)))}
             || {Action, Bindings} <- [
                    {retry, #{~"id" => ~"7"}},
                    {cancel, #{~"id" => ~"7"}},
                    {redrive, #{~"id" => ~"7"}},
                    {redrive_all, #{}}
                ]
            ],
    [
        ?assertEqual(
            {Seed, N, Where, []},
            {Seed, N, Where, [Field || shows(Html), Field <- showing(Job)]}
        )
     || {Where, Html} <- Shown
    ].

shows(Html) ->
    binary:match(iolist_to_binary(Html), ?MARKER) =/= nomatch.

%% The fields of `Job` that show the secret on their own, as they were given.
showing(Job) ->
    [
        {Field, Value}
     || Field := Value <- maps:with([args, meta, tags, errors], Job),
        shows(
            shigoto_board_html:jobs_html(
                [#{id => 7, state => ~"discarded", Field => Value}], #{page => 1}
            )
        )
    ].

answer({status, 200, _Headers, Body}) -> Body.

frame(View) ->
    Test = self(),
    Viewer = spawn(fun() ->
        Test ! {subscribed, self(), ?POLLER:subscribe(View, {key, self()})},
        receive
            {shigoto_board_frame, Frame} -> Test ! {frame, self(), Frame}
        end
    end),
    receive
        {subscribed, Viewer, {ok, _Poller}} -> ok
    after 5000 -> error(viewer_did_not_subscribe)
    end,
    ?POLLER ! tick,
    receive
        {frame, Viewer, Frame} -> Frame
    after 5000 -> error(no_frame)
    end.

action_req(Bindings) ->
    Token = binary:copy(~"t", 43),
    #{
        bindings => Bindings,
        qs => ~"",
        headers => #{
            ~"host" => ~"board.test",
            ~"sec-fetch-site" => ~"same-origin",
            ~"cookie" => <<"shigoto_board_csrf=", Token/binary>>,
            ~"x-csrf-token" => Token
        }
    }.

%% ---------------------------------------------------------------------------
%% jobs
%% ---------------------------------------------------------------------------

job(N) ->
    Planted = planted(),
    #{
        id => 7,
        worker => ~"mailer",
        queue => ~"default",
        state => one_of([~"available", ~"retryable", ~"discarded", ~"executing"]),
        attempt => N rem 4,
        max_attempts => 3,
        args => as_given(document(lists:member(args, Planted))),
        meta => as_given(document(lists:member(meta, Planted))),
        tags => as_given(tags(lists:member(tags, Planted))),
        errors => as_given(errors(lists:member(errors, Planted)))
    }.

%% Where the secret goes: at least one of the four.
planted() ->
    case [Field || Field <- [args, meta, tags, errors], rand:uniform(2) =:= 1] of
        [] -> [one_of([args, meta, tags, errors])];
        Fields -> Fields
    end.

%% A row holds a document, tags and errors decoded or as JSON text.
as_given(Term) ->
    case rand:uniform(2) of
        1 -> Term;
        2 -> iolist_to_binary(json:encode(Term))
    end.

document(Planted) ->
    Plain = #{Key => plain_value(2) || Key <- some(plain_keys())},
    case Planted of
        false -> Plain;
        true -> nested(rand:uniform(4) - 1, maps:merge(Plain, secret_entry()))
    end.

nested(0, Map) ->
    Map;
nested(Depth, Map) ->
    Inner =
        case rand:uniform(2) of
            1 -> Map;
            2 -> [plain_value(1), Map]
        end,
    nested(Depth - 1, #{one_of(plain_keys()) => Inner, ~"n" => Depth}).

secret_entry() ->
    case rand:uniform(2) of
        1 -> #{one_of(masked_keys()) => secret_value()};
        2 -> #{one_of(plain_keys()) => text_with_secret(2048)}
    end.

secret_value() ->
    one_of([
        ?MARKER,
        [?MARKER, ~"x"],
        #{~"value" => ?MARKER, ~"n" => 1},
        <<(binary:copy(~"pad ", 600))/binary, (?MARKER)/binary>>,
        <<"enc-like:", (?MARKER)/binary>>
    ]).

tags(Planted) ->
    Plain = some([~"tenant:acme", ~"nightly", ~"eu-north", ~"retry"]),
    case Planted of
        false -> Plain;
        true -> Plain ++ [text_with_secret(256)]
    end.

errors(Planted) ->
    Plain = [
        #{~"attempt" => N, ~"error" => one_of(plain_texts()), ~"at" => ~"2026-11-15T10:00:00Z"}
     || N <- lists:seq(1, rand:uniform(3) - 1)
    ],
    case Planted of
        false ->
            Plain;
        true ->
            Text = text_with_secret(2048),
            Plain ++
                [
                    one_of([
                        #{~"attempt" => 3, ~"error" => Text},
                        #{~"attempt" => 3, ~"error" => printed({failed, Text})},
                        #{~"attempt" => 3, ~"error" => printed(#{reason => Text, n => 1})},
                        #{~"attempt" => 3, ~"error" => Text, ~"snoozed" => 30},
                        Text
                    ])
                ]
    end.

%% As Shigoto stores the reason of a failed run.
printed(Term) ->
    iolist_to_binary(io_lib:format(~"~0tp", [Term])).

%% The secret in one of the forms the board tells from the text around it,
%% after text that ends a word and, some of the time, long enough for a cut
%% at `Limit` bytes to fall in or near the secret.
text_with_secret(Limit) ->
    Form = one_of(forms()),
    Before = one_of([~"", ~"failed: ", ~"{error,", ~"[", ~"(", ~"retry; ", ~"said \"", ~"x, "]),
    Padding =
        case rand:uniform(3) of
            1 ->
                Room = Limit - byte_size(Before) - rand:uniform(byte_size(Form) + 4),
                Words = binary:copy(~"lorem ipsum ", Limit div 12 + 1),
                <<(binary:part(Words, 0, Room))/binary, " ">>;
            _ ->
                ~""
        end,
    After = one_of([~"", ~" rest", ~", n: 1", ~"; more", ~"}", ~" and a password"]),
    <<Padding/binary, Before/binary, Form/binary, After/binary>>.

forms() ->
    M = ?MARKER,
    [
        <<"password=", M/binary>>,
        <<"PASSWORD = ", M/binary>>,
        <<"db_password: ", M/binary>>,
        <<"\"password\":\"", M/binary, " ", M/binary, "\"">>,
        <<"\\\"api_key\\\":\\\"", M/binary, " ", M/binary, "\\\"">>,
        <<"#{token => \"", M/binary, " ", M/binary, "\"}">>,
        <<"#{secret := <<\"", M/binary, "\">>}">>,
        <<"{password,\"", M/binary, " ", M/binary, "\"}">>,
        <<"[{<<\"token\">>,<<\"", M/binary, "\">>}]">>,
        <<"Bearer ", M/binary>>,
        <<"Authorization: Basic ", M/binary>>,
        <<"postgres://app:", M/binary, "@db.internal/prod">>,
        <<"https://", M/binary, "@git.example/o/r">>,
        <<"/cb?access_token=", M/binary, "&state=1">>,
        <<"api_key = '", M/binary, " ", M/binary, "'">>,
        <<"pin=", M/binary>>,
        <<"x-api-key: ", M/binary>>,
        <<"user.ssn=", M/binary>>,
        <<"otp: ", M/binary>>,
        <<"apiKey=", M/binary>>
    ].

masked_keys() ->
    [
        ~"password",
        ~"Password",
        ~"db_password",
        ~"passwd",
        ~"passphrase",
        ~"secret",
        ~"client_secret",
        ~"token",
        ~"accessToken",
        ~"refresh_tokens",
        ~"credentials",
        ~"Authorization",
        ~"cookie",
        ~"session_id",
        ~"x_signature",
        ~"privateKey",
        ~"apikey",
        ~"api_key",
        ~"apiKey",
        ~"x-api-key",
        ~"key",
        ~"keys",
        ~"pwd",
        ~"pass",
        ~"pin",
        ~"cardPin",
        ~"jwt",
        ~"otp",
        ~"ssn",
        ~"user_ssn",
        ~"SSN",
        ~"cvv",
        ~"iban"
    ].

plain_keys() ->
    [~"to", ~"subject", ~"user_id", ~"note", ~"attempts", ~"className", ~"items", ~"region"].

plain_texts() ->
    [~"timeout", ~"exit:{noproc,{gen_server,call,[db,get]}}", ~"connection refused", ~"ok"].

plain_value(0) ->
    one_of([1, true, null, 0.5, ~"ada@example.com", ~"plain text"]);
plain_value(Depth) ->
    case rand:uniform(4) of
        1 -> [plain_value(Depth - 1), plain_value(0)];
        2 -> #{one_of(plain_keys()) => plain_value(Depth - 1)};
        _ -> plain_value(0)
    end.

one_of(List) ->
    lists:nth(rand:uniform(length(List)), List).

some(List) ->
    [Element || Element <- List, rand:uniform(2) =:= 1].

%% ---------------------------------------------------------------------------
%% fixtures
%% ---------------------------------------------------------------------------

start() ->
    application:set_env(shigoto_board, prefix, ~"/shigoto"),
    application:set_env(shigoto_board, refresh_ms, 600000),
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
    stunt:expect(shigoto, retry, 2, ok),
    stunt:expect(shigoto, cancel, 2, ok),
    stunt:expect(shigoto, get_job, fun(_Id) -> {ok, planted_job()} end),
    stunt:expect(shigoto_dashboard, stale_jobs, fun() -> {ok, [planted_job()]} end),
    stunt:expect(shigoto_dashboard, search_jobs, fun(_Filters) -> {ok, [planted_job()]} end),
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
     || Key <- [prefix, refresh_ms, planted_secret_test_job]
    ],
    ok = logger:set_primary_config(level, Level).

planted_job() ->
    {ok, Job} = application:get_env(shigoto_board, planted_secret_test_job),
    Job.
