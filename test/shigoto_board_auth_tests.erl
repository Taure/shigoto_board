-module(shigoto_board_auth_tests).
-include_lib("eunit/include/eunit.hrl").

-define(SERVER, shigoto_board_test_server).
-define(AUTH, {shigoto_board_test_auth, operators_only}).

%% ---------------------------------------------------------------------------
%% route build
%% ---------------------------------------------------------------------------

config_test_() ->
    {foreach, fun quiet/0, fun restore/1, [
        fun missing_auth_refuses_to_mount/0,
        fun invalid_auth_refuses_to_mount/0,
        fun unexported_callback_refuses_to_mount/0,
        fun none_is_an_explicit_opt_out/0,
        fun callback_secures_every_route/0
    ]}.

quiet() ->
    #{level := Level} = logger:get_primary_config(),
    ok = logger:set_primary_config(level, critical),
    application:unset_env(shigoto_board, auth),
    Level.

restore(Level) ->
    application:unset_env(shigoto_board, auth),
    ok = logger:set_primary_config(level, Level).

missing_auth_refuses_to_mount() ->
    ?assertEqual({error, auth_not_configured}, shigoto_board:auth()),
    ?assertError(
        {shigoto_board_refusing_to_mount, auth_not_configured},
        shigoto_board_router:routes(dev)
    ).

invalid_auth_refuses_to_mount() ->
    [
        begin
            application:set_env(shigoto_board, auth, Value),
            ?assertError(
                {shigoto_board_refusing_to_mount, {invalid_auth, Value}},
                shigoto_board_router:routes(dev)
            )
        end
     || Value <- [false, true, undefined, ~"none", "none", fun erlang:is_map/1, {a, b, c}, []]
    ].

unexported_callback_refuses_to_mount() ->
    [
        begin
            application:set_env(shigoto_board, auth, {Module, Function}),
            ?assertError(
                {shigoto_board_refusing_to_mount,
                    {auth_callback_not_exported, {Module, Function, 1}}},
                shigoto_board_router:routes(dev)
            )
        end
     || {Module, Function} <- [
            {shigoto_board_no_such_module, check},
            {shigoto_board_test_auth, no_such_function},
            {shigoto_board_test_auth, not_a_callback}
        ]
    ].

none_is_an_explicit_opt_out() ->
    application:set_env(shigoto_board, auth, none),
    ?assertEqual([false], [maps:get(security, Group) || Group <- shigoto_board_router:routes(dev)]).

callback_secures_every_route() ->
    application:set_env(shigoto_board, auth, ?AUTH),
    Groups = shigoto_board_router:routes(dev),
    ?assertEqual(
        [fun shigoto_board_test_auth:operators_only/1],
        [maps:get(security, Group) || Group <- Groups]
    ),
    ?assertEqual(1, length(Groups)).

%% ---------------------------------------------------------------------------
%% mounted in Nova
%% ---------------------------------------------------------------------------

nova_refuses_to_start_without_auth_test() ->
    ?assertError(
        {nova_did_not_start, _},
        ?SERVER:start([{prefix, ~"/shigoto"}])
    ).

mounted_test_() ->
    {setup,
        fun() ->
            ?SERVER:start([
                {prefix, ~"/shigoto"},
                {auth, ?AUTH},
                {test_login, {~"operator", ~"correct horse"}}
            ])
        end,
        fun ?SERVER:stop/1, fun(Server) ->
            [
                {"every route asks for credentials", fun() -> anonymous_is_rejected(Server) end},
                {"wrong credentials are rejected", fun() -> wrong_login_is_rejected(Server) end},
                {"valid credentials get through", fun() -> valid_login_is_accepted(Server) end}
            ]
        end}.

anonymous_is_rejected(Server) ->
    [
        begin
            Response = ?SERVER:request(Server, Line, [{~"content-length", ~"0"}]),
            ?assertEqual({Line, 401}, {Line, ?SERVER:status(Response)}),
            ?assertEqual(
                ~"Basic realm=\"shigoto\"", ?SERVER:header(~"www-authenticate", Response)
            ),
            ?assertEqual(nomatch, binary:match(?SERVER:body(Response), ~"Shigoto Board"))
        end
     || Line <- request_lines()
    ],
    ?assertEqual(0, meck:num_calls(shigoto, pause_queue, '_')),
    ?assertEqual(0, meck:num_calls(shigoto, retry, '_')),
    ?assertEqual(0, meck:num_calls(shigoto, cancel, '_')),
    ?assertEqual(0, meck:num_calls(shigoto, retry_by, '_')).

wrong_login_is_rejected(Server) ->
    [
        ?assertEqual(
            401,
            ?SERVER:status(
                ?SERVER:request(Server, ~"GET /shigoto/ HTTP/1.1", [{~"authorization", Value}])
            )
        )
     || Value <- [
            basic(~"operator", ~"wrong"),
            basic(~"someone", ~"correct horse"),
            ~"Basic",
            ~"Basic !!!",
            ~"Bearer abc"
        ]
    ].

valid_login_is_accepted(Server) ->
    Login = [{~"authorization", basic(~"operator", ~"correct horse")}],
    Page = ?SERVER:request(Server, ~"GET /shigoto/queues HTTP/1.1", Login),
    ?assertEqual(200, ?SERVER:status(Page)),
    ?assertNotEqual(nomatch, binary:match(?SERVER:body(Page), ~"Shigoto Board")),
    Asset = ?SERVER:request(Server, ~"GET /shigoto/assets/js/datastar.js HTTP/1.1", Login),
    ?assertEqual(200, ?SERVER:status(Asset)).

request_lines() ->
    [
        ~"GET /shigoto/ HTTP/1.1",
        ~"GET /shigoto/queues HTTP/1.1",
        ~"GET /shigoto/workers HTTP/1.1",
        ~"GET /shigoto/jobs HTTP/1.1",
        ~"GET /shigoto/batches HTTP/1.1",
        ~"GET /shigoto/cron HTTP/1.1",
        ~"GET /shigoto/failures HTTP/1.1",
        ~"GET /shigoto/dlq HTTP/1.1",
        ~"GET /shigoto/sse/queues HTTP/1.1",
        ~"GET /shigoto/heartbeat HTTP/1.1",
        ~"GET /shigoto/assets/js/datastar.js HTTP/1.1",
        ~"GET /shigoto/assets/css/shigoto_board.css HTTP/1.1",
        ~"POST /shigoto/queues/default/pause HTTP/1.1",
        ~"POST /shigoto/queues/default/resume HTTP/1.1",
        ~"POST /shigoto/jobs/1/retry HTTP/1.1",
        ~"POST /shigoto/jobs/1/cancel HTTP/1.1",
        ~"POST /shigoto/dlq/1/redrive HTTP/1.1",
        ~"POST /shigoto/dlq/redrive-all HTTP/1.1"
    ].

basic(User, Password) ->
    <<"Basic ", (base64:encode(<<User/binary, ":", Password/binary>>))/binary>>.
