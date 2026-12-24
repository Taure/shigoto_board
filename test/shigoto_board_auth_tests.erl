-module(shigoto_board_auth_tests).
-include_lib("eunit/include/eunit.hrl").

-define(SERVER, shigoto_board_test_server).
-define(AUTH, {shigoto_board_test_auth, operators_only}).
-define(BY_ROLE, {shigoto_board_test_auth, by_role}).
-define(ATTEMPTS, [
    {view, view},
    {pause_queue, {action, pause_queue}},
    {resume_queue, {action, resume_queue}},
    {retry_job, {action, retry_job}},
    {cancel_job, {action, cancel_job}},
    {redrive_job, {action, redrive_job}},
    {redrive_all, {action, redrive_all}}
]).

%% ---------------------------------------------------------------------------
%% route build
%% ---------------------------------------------------------------------------

config_test_() ->
    {foreach, fun quiet/0, fun restore/1, [
        fun missing_auth_refuses_to_mount/0,
        fun invalid_auth_refuses_to_mount/0,
        fun unexported_callback_refuses_to_mount/0,
        fun none_is_an_explicit_opt_out/0,
        fun none_is_accepted_only_in_dev/0,
        fun none_is_refused_when_nova_names_no_environment/0,
        fun callback_secures_every_route/0,
        fun a_hook_with_two_arguments_is_told_the_attempt/0,
        fun a_hook_with_one_argument_is_asked_as_before/0,
        fun a_hook_with_both_arities_is_told_the_attempt/0,
        fun a_read_only_answer_stops_every_action/0,
        fun a_read_only_marker_is_the_atom_true_or_false/0,
        fun a_client_is_a_name_of_bounded_size/0,
        fun nothing_passes_without_a_hook/0,
        fun role_is_read_from_the_auth_data/0,
        fun a_client_is_the_hooks_key_or_the_peer_address/0
    ]}.

quiet() ->
    #{level := Level} = logger:get_primary_config(),
    ok = logger:set_primary_config(level, critical),
    application:unset_env(shigoto_board, auth),
    Level.

restore(Level) ->
    application:unset_env(shigoto_board, auth),
    application:unset_env(nova, environment),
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
                    {auth_callback_not_exported, {Module, Function, [1, 2]}}},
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
    ?assertEqual(
        [false],
        lists:usort([maps:get(security, Group) || Group <- shigoto_board_router:routes(dev)])
    ).

%% Nova hands the router the environment the host named. A board that asks
%% nobody is for a machine of one's own.
none_is_accepted_only_in_dev() ->
    application:set_env(shigoto_board, auth, none),
    [
        begin
            Refused = {auth_none_in_production, Environment},
            ?assertEqual({error, Refused}, shigoto_board:auth(Environment)),
            ?assertError(
                {shigoto_board_refusing_to_mount, Refused},
                shigoto_board_router:routes(Environment)
            ),
            application:set_env(nova, environment, Environment),
            ?assertEqual(
                {error, {shigoto_board_refusing_to_start, Refused}},
                shigoto_board_app:start(normal, [])
            ),
            ?assertEqual(undefined, whereis(shigoto_board_sup))
        end
     || Environment <- [
            prod,
            production,
            'PROD',
            ~"prod",
            "production",
            test,
            staging,
            preprod,
            undefined,
            42,
            ~"dev",
            "dev",
            [prod],
            ~"prod\n"
        ]
    ],
    [
        begin
            ?assertEqual({Environment, {ok, none}}, {Environment, shigoto_board:auth(Environment)}),
            ?assertMatch([#{security := false} | _], shigoto_board_router:routes(Environment))
        end
     || Environment <- [dev]
    ],
    application:set_env(shigoto_board, auth, ?AUTH),
    ?assertEqual({ok, ?AUTH}, shigoto_board:auth(prod)),
    ?assertMatch(
        [#{security := Asked} | _] when is_function(Asked, 1), shigoto_board_router:routes(prod)
    ),
    Log = shigoto_board_test_log:start(),
    try
        application:set_env(shigoto_board, auth, none),
        ?assertMatch([_ | _], shigoto_board_router:routes(dev)),
        ?assertError(_, shigoto_board_router:routes(prod)),
        ?assertMatch(
            [
                #{level := warning, msg := ~"shigoto_board_mounted_without_auth"},
                #{
                    level := error,
                    msg := ~"shigoto_board_refusing_to_mount",
                    reason := {auth_none_in_production, prod}
                }
            ],
            shigoto_board_test_log:events()
        )
    after
        shigoto_board_test_log:stop(Log)
    end.

%% Nova v0.19.0 takes a node that names no environment to be `prod`.
none_is_refused_when_nova_names_no_environment() ->
    application:unset_env(nova, environment),
    application:set_env(shigoto_board, auth, none),
    ?assertEqual(
        {error, {shigoto_board_refusing_to_start, {auth_none_in_production, prod}}},
        shigoto_board_app:start(normal, [])
    ).

callback_secures_every_route() ->
    [
        begin
            application:set_env(shigoto_board, auth, Auth),
            [#{routes := Viewing} | Acting] = Groups = shigoto_board_router:routes(dev),
            ?assertEqual(
                [
                    fun shigoto_board_auth:view/1,
                    fun shigoto_board_auth:pause_queue/1,
                    fun shigoto_board_auth:resume_queue/1,
                    fun shigoto_board_auth:retry_job/1,
                    fun shigoto_board_auth:cancel_job/1,
                    fun shigoto_board_auth:redrive_all/1,
                    fun shigoto_board_auth:redrive_job/1
                ],
                [maps:get(security, Group) || Group <- Groups]
            ),
            ?assertEqual(
                [
                    {"/queues/:queue/pause", [post]},
                    {"/queues/:queue/resume", [post]},
                    {"/jobs/:id/retry", [post]},
                    {"/jobs/:id/cancel", [post]},
                    {"/dlq/redrive-all", [post]},
                    {"/dlq/:id/redrive", [post]}
                ],
                [
                    {Path, Methods}
                 || #{routes := [{Path, _Controller, #{methods := Methods}}]} <- Acting
                ]
            ),
            ?assertEqual(
                [[get]],
                lists:usort([
                    Methods
                 || {_Path, _Controller, #{methods := Methods}} <- Viewing
                ])
            )
        end
     || Auth <- [?AUTH, ?BY_ROLE]
    ].

a_hook_with_two_arguments_is_told_the_attempt() ->
    stunt:new(shigoto_board_auth_hook, [non_strict]),
    try
        stunt:expect(shigoto_board_auth_hook, check, fun(_Req, Attempt) -> {true, Attempt} end),
        application:set_env(shigoto_board, auth, {shigoto_board_auth_hook, check}),
        ?assertEqual({ok, {shigoto_board_auth_hook, check}}, shigoto_board:auth()),
        [
            ?assertEqual({true, Attempt}, shigoto_board_auth:Callback(#{path => ~"/x"}))
         || {Callback, Attempt} <- ?ATTEMPTS
        ],
        ?assertEqual(
            [#{path => ~"/x"}],
            lists:usort([
                Req
             || {_Pid, {shigoto_board_auth_hook, check, [Req, _Attempt]}, _Answer} <-
                    stunt:history(shigoto_board_auth_hook)
            ])
        )
    after
        stunt:unload(shigoto_board_auth_hook)
    end.

a_hook_with_one_argument_is_asked_as_before() ->
    stunt:new(shigoto_board_auth_hook, [non_strict]),
    try
        [
            begin
                stunt:expect(shigoto_board_auth_hook, check, fun(#{path := ~"/x"}) -> Answer end),
                application:set_env(shigoto_board, auth, {shigoto_board_auth_hook, check}),
                [
                    ?assertEqual(
                        {Callback, Answer},
                        {Callback, shigoto_board_auth:Callback(#{path => ~"/x"})}
                    )
                 || {Callback, _Attempt} <- ?ATTEMPTS
                ]
            end
         || Answer <- [
                true,
                {true, #{user => ~"ops"}},
                false,
                {false, 401, #{}},
                {redirect, "/login"},
                nonsense
            ]
        ]
    after
        stunt:unload(shigoto_board_auth_hook)
    end.

a_hook_with_both_arities_is_told_the_attempt() ->
    stunt:new(shigoto_board_auth_hook, [non_strict]),
    try
        stunt:expect(shigoto_board_auth_hook, check, fun(_Req) -> {true, one_argument} end),
        stunt:expect(shigoto_board_auth_hook, check, fun(_Req, Attempt) -> {true, Attempt} end),
        application:set_env(shigoto_board, auth, {shigoto_board_auth_hook, check}),
        [
            ?assertEqual({true, Attempt}, shigoto_board_auth:Callback(#{path => ~"/x"}))
         || {Callback, Attempt} <- ?ATTEMPTS
        ],
        ?assertEqual(0, stunt:num_calls(shigoto_board_auth_hook, check, ['_']))
    after
        stunt:unload(shigoto_board_auth_hook)
    end.

a_read_only_answer_stops_every_action() ->
    stunt:new(shigoto_board_auth_hook, [non_strict]),
    try
        ReadOnly = {true, #{user => ~"auditor", shigoto_board_read_only => true}},
        [
            begin
                stunt:expect(shigoto_board_auth_hook, check, Hook),
                application:set_env(shigoto_board, auth, {shigoto_board_auth_hook, check}),
                ?assertEqual(ReadOnly, shigoto_board_auth:view(#{})),
                [
                    ?assertEqual(
                        {Callback, {false, 403, #{}}}, {Callback, shigoto_board_auth:Callback(#{})}
                    )
                 || {Callback, {action, _Action}} <- ?ATTEMPTS
                ]
            end
         || Hook <- [fun(_Req) -> ReadOnly end, fun(_Req, _Attempt) -> ReadOnly end]
        ]
    after
        stunt:unload(shigoto_board_auth_hook)
    end.

a_read_only_marker_is_the_atom_true_or_false() ->
    stunt:new(shigoto_board_auth_hook, [non_strict]),
    Log = shigoto_board_test_log:start(),
    try
        application:set_env(shigoto_board, auth, {shigoto_board_auth_hook, check}),
        [
            begin
                Answer = {true, #{user => ~"ops", shigoto_board_read_only => Marker}},
                stunt:expect(shigoto_board_auth_hook, check, Hook(Answer)),
                [
                    begin
                        ?assertEqual(
                            {Marker, Callback, {false, 403, #{}}},
                            {Marker, Callback, shigoto_board_auth:Callback(#{path => ~"/shigoto"})}
                        ),
                        ?assertMatch(
                            [
                                #{
                                    level := warning,
                                    msg := ~"shigoto_board_auth_data_invalid",
                                    key := shigoto_board_read_only,
                                    path := ~"/shigoto"
                                }
                            ],
                            shigoto_board_test_log:events()
                        )
                    end
                 || {Callback, _Attempt} <- ?ATTEMPTS
                ],
                ?assertEqual(
                    {Marker, viewer},
                    {Marker,
                        shigoto_board_auth:role(#{
                            auth_data => #{shigoto_board_read_only => Marker}
                        })}
                ),
                [Event] = shigoto_board_test_log:events(),
                ?assertEqual(
                    {Marker, nomatch},
                    {Marker,
                        binary:match(
                            iolist_to_binary(io_lib:format(~"~0tp", [Event])), ~"secret-marker"
                        )}
                )
            end
         || Hook <- [
                fun(Answer) -> fun(_Req) -> Answer end end,
                fun(Answer) -> fun(_Req, _Attempt) -> Answer end end
            ],
            Marker <- [~"secret-marker", "secret-marker", 1, 0, yes, undefined, null, ~"false"]
        ],
        Operator = {true, #{user => ~"ops", shigoto_board_read_only => false}},
        stunt:expect(shigoto_board_auth_hook, check, fun(_Req, _Attempt) -> Operator end),
        [
            ?assertEqual({Callback, Operator}, {Callback, shigoto_board_auth:Callback(#{})})
         || {Callback, _Attempt} <- ?ATTEMPTS
        ],
        ?assertEqual(operator, shigoto_board_auth:role(#{auth_data => element(2, Operator)})),
        ?assertEqual([], shigoto_board_test_log:events())
    after
        shigoto_board_test_log:stop(Log),
        stunt:unload(shigoto_board_auth_hook)
    end.

nothing_passes_without_a_hook() ->
    [
        begin
            Set(),
            [
                ?assertEqual(
                    {Callback, {false, 403, #{}}}, {Callback, shigoto_board_auth:Callback(#{})}
                )
             || {Callback, _Attempt} <- ?ATTEMPTS
            ]
        end
     || Set <- [
            fun() -> application:unset_env(shigoto_board, auth) end,
            fun() -> application:set_env(shigoto_board, auth, none) end,
            fun() -> application:set_env(shigoto_board, auth, true) end,
            fun() -> application:set_env(shigoto_board, auth, {shigoto_board_test_auth, gone}) end
        ]
    ].

role_is_read_from_the_auth_data() ->
    ?assertEqual(
        viewer, shigoto_board_auth:role(#{auth_data => #{shigoto_board_read_only => true}})
    ),
    ?assertEqual(
        viewer,
        shigoto_board_auth:role(#{auth_data => #{user => 1, shigoto_board_read_only => true}})
    ),
    [
        ?assertEqual({Req, operator}, {Req, shigoto_board_auth:role(Req)})
     || Req <- [
            #{},
            #{auth_data => #{}},
            #{auth_data => #{shigoto_board_read_only => false}},
            #{auth_data => shigoto_board_read_only},
            #{auth_data => [{shigoto_board_read_only, true}]},
            #{headers => #{~"shigoto_board_read_only" => ~"true"}}
        ]
    ].

a_client_is_the_hooks_key_or_the_peer_address() ->
    Peer = {{192, 0, 2, 7}, 50123},
    [
        ?assertEqual({Req, Client}, {Req, shigoto_board_auth:client(Req)})
     || {Req, Client} <- [
            {#{auth_data => #{shigoto_board_client => ~"u1"}, peer => Peer}, {key, ~"u1"}},
            {#{auth_data => #{shigoto_board_client => ops}}, {key, ops}},
            {#{auth_data => #{user => ~"u1"}, peer => Peer}, {peer, {192, 0, 2, 7}}},
            {#{auth_data => ~"u1", peer => Peer}, {peer, {192, 0, 2, 7}}},
            {#{peer => {{0, 0, 0, 0, 0, 0, 0, 1}, 4000}}, {peer, {0, 0, 0, 0, 0, 0, 0, 1}}},
            {
                #{peer => Peer, headers => #{~"x-forwarded-for" => ~"203.0.113.9"}},
                {peer, {192, 0, 2, 7}}
            },
            {#{}, unknown},
            {#{peer => undefined}, unknown}
        ]
    ].

a_client_is_a_name_of_bounded_size() ->
    Peer = {{192, 0, 2, 7}, 50123},
    Log = shigoto_board_test_log:start(),
    try
        Longest = binary:copy(~"u", 255),
        ?assertEqual(
            {key, Longest},
            shigoto_board_auth:client(#{auth_data => #{shigoto_board_client => Longest}})
        ),
        ?assertEqual([], shigoto_board_test_log:events()),
        shigoto_board_auth:forget_warnings(),
        [
            ?assertEqual(
                {Key, {peer, {192, 0, 2, 7}}},
                {Key,
                    shigoto_board_auth:client(#{
                        auth_data => #{shigoto_board_client => Key}, peer => Peer
                    })}
            )
         || Key <- [42, {user, 7}, "u1", #{id => 1}, binary:copy(~"u", 256), ~"", 1.5]
        ],
        ?assertEqual(
            unknown, shigoto_board_auth:client(#{auth_data => #{shigoto_board_client => 42}})
        ),
        ?assertMatch(
            [
                #{
                    level := warning,
                    msg := ~"shigoto_board_auth_data_invalid",
                    key := shigoto_board_client
                }
            ],
            shigoto_board_test_log:events()
        )
    after
        shigoto_board_test_log:stop(Log)
    end.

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
    ?assertEqual(0, stunt:num_calls(shigoto, pause_queue, '_')),
    ?assertEqual(0, stunt:num_calls(shigoto, retry, '_')),
    ?assertEqual(0, stunt:num_calls(shigoto, cancel, '_')).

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

%% ---------------------------------------------------------------------------
%% who may do what
%% ---------------------------------------------------------------------------

roles_test_() ->
    {setup,
        fun() ->
            ?SERVER:start([
                {prefix, ~"/shigoto"},
                {auth, ?BY_ROLE},
                {refresh_ms, 30},
                {test_logins, [
                    {~"olive", ~"operator pw", operator},
                    {~"vera", ~"viewer pw", viewer},
                    {~"aud", ~"auditor pw", auditor},
                    {~"pat", ~"pauser pw", pauser}
                ]}
            ])
        end,
        fun ?SERVER:stop/1, fun(Server) ->
            [
                {"an operator sees the buttons and may act", fun() -> operator_acts(Server) end},
                {"a viewer sees no buttons", fun() -> viewer_sees_no_buttons(Server) end},
                {"a viewer may not act", fun() -> viewer_may_not_act(Server) end},
                {"a hook can refuse actions by itself", fun() -> auditor_is_refused(Server) end},
                {"a hook can allow some actions", fun() -> pauser_only_pauses(Server) end},
                {"anonymous gets nothing", fun() -> anonymous_gets_nothing(Server) end},
                {"a hook that fails lets nothing through", fun() -> a_failing_hook(Server) end}
            ]
        end}.

operator_acts(Server) ->
    Login = login(~"olive", ~"operator pw"),
    rows(),
    [
        ?assertNotEqual({Page, nomatch}, {Page, binary:match(page(Server, Page, Login), Button)})
     || {Page, Button} <- buttons()
    ],
    ?assertNotEqual(nomatch, binary:match(frame(Server, ~"queues", Login), ~"data-board-action")),
    stunt:reset(shigoto),
    [
        ?assertEqual({Path, 200}, {Path, ?SERVER:status(post(Server, Path, Login))})
     || Path <- action_paths()
    ],
    ?assertEqual(1, stunt:num_calls(shigoto, pause_queue, '_')),
    ?assertEqual(1, stunt:num_calls(shigoto, resume_queue, '_')),
    ?assertEqual(2, stunt:num_calls(shigoto, retry, '_')),
    ?assertEqual(1, stunt:num_calls(shigoto, cancel, '_')).

viewer_sees_no_buttons(Server) ->
    Login = login(~"vera", ~"viewer pw"),
    rows(),
    [
        begin
            Body = page(Server, Page, Login),
            ?assertEqual({Page, nomatch}, {Page, binary:match(Body, ~"data-board-action")}),
            ?assertEqual({Page, nomatch}, {Page, binary:match(Body, ~"Actions")}),
            ?assertEqual({Page, nomatch}, {Page, binary:match(Body, ~"@post")}),
            ?assertNotEqual({Page, nomatch}, {Page, binary:match(Body, ~"<td>default</td>")})
        end
     || {Page, _Button} <- buttons()
    ],
    [
        begin
            Frame = frame(Server, Page, Login),
            ?assertNotEqual({Page, nomatch}, {Page, binary:match(Frame, ~"unmistakable_worker")}),
            ?assertEqual({Page, nomatch}, {Page, binary:match(Frame, ~"data-board-action")}),
            ?assertEqual({Page, nomatch}, {Page, binary:match(Frame, ~"Actions")})
        end
     || Page <- [~"jobs", ~"dlq"]
    ].

%% A hook that raises has not said yes.
a_failing_hook(Server) ->
    Login = login(~"olive", ~"operator pw"),
    [{_Name, Authorization}] = Login,
    rows(),
    stunt:reset([shigoto, shigoto_dashboard]),
    Log = shigoto_board_test_log:start(),
    application:set_env(shigoto_board, test_hook_fails_for, Authorization),
    try
        [
            begin
                Response = ?SERVER:request(Server, Line, Login ++ [{~"content-length", ~"0"}]),
                ?assertEqual({Line, 500}, {Line, ?SERVER:status(Response)}),
                ?assertEqual(
                    {Line, nomatch},
                    {Line, binary:match(?SERVER:body(Response), ~"unmistakable_worker")}
                )
            end
         || Line <- request_lines()
        ],
        ?assertEqual([], stunt:history(shigoto)),
        ?assertEqual([], stunt:history(shigoto_dashboard))
    after
        application:unset_env(shigoto_board, test_hook_fails_for),
        shigoto_board_test_log:stop(Log)
    end,
    ?assertEqual(200, ?SERVER:status(get(Server, ~"/shigoto/queues", Login))).

viewer_may_not_act(Server) ->
    refused_every_action(Server, login(~"vera", ~"viewer pw")).

auditor_is_refused(Server) ->
    Login = login(~"aud", ~"auditor pw"),
    refused_every_action(Server, Login),
    ?assertEqual(200, ?SERVER:status(get(Server, ~"/shigoto/queues", Login))).

pauser_only_pauses(Server) ->
    Login = login(~"pat", ~"pauser pw"),
    stunt:reset(shigoto),
    ?assertEqual(
        [200, 200, 403, 403, 403, 403],
        [?SERVER:status(post(Server, Path, Login)) || Path <- action_paths()]
    ),
    ?assertEqual(1, stunt:num_calls(shigoto, pause_queue, '_')),
    ?assertEqual(1, stunt:num_calls(shigoto, resume_queue, '_')),
    ?assertEqual(0, stunt:num_calls(shigoto, retry, '_')),
    ?assertEqual(0, stunt:num_calls(shigoto, cancel, '_')).

anonymous_gets_nothing(Server) ->
    stunt:reset(shigoto),
    [
        ?assertEqual({Line, 401}, {Line, ?SERVER:status(?SERVER:request(Server, Line, Headers))})
     || Line <- request_lines(),
        Headers <- [
            [{~"content-length", ~"0"}],
            [{~"content-length", ~"0"}, {~"authorization", basic(~"vera", ~"operator pw")}]
        ]
    ],
    ?assertEqual(0, length(stunt:history(shigoto))).

refused_every_action(Server, Login) ->
    stunt:reset(shigoto),
    [
        ?assertEqual({Path, 403}, {Path, ?SERVER:status(post(Server, Path, Login))})
     || Path <- action_paths()
    ],
    ?assertEqual(0, length(stunt:history(shigoto))).

buttons() ->
    [
        {~"queues", ~"/shigoto/queues/default/pause"},
        {~"jobs", ~"/shigoto/jobs/7/cancel"},
        {~"dlq", ~"/shigoto/dlq/7/redrive"},
        {~"dlq", ~"/shigoto/dlq/redrive-all"}
    ].

rows() ->
    stunt:expect(shigoto_dashboard, search_jobs, fun(Filters) ->
        State = maps:get(state, Filters, ~"available"),
        {ok, [#{id => 7, worker => ~"unmistakable_worker", queue => ~"default", state => State}]}
    end),
    stunt:expect(
        shigoto_dashboard,
        queue_stats,
        0,
        {ok, [#{queue => ~"default", worker => ~"unmistakable_worker", available => 1}]}
    ).

action_paths() ->
    [
        ~"/shigoto/queues/default/pause",
        ~"/shigoto/queues/default/resume",
        ~"/shigoto/jobs/7/retry",
        ~"/shigoto/jobs/7/cancel",
        ~"/shigoto/dlq/7/redrive",
        ~"/shigoto/dlq/redrive-all"
    ].

login(User, Password) ->
    [{~"authorization", basic(User, Password)}].

get(Server, Path, Login) ->
    ?SERVER:request(Server, [~"GET ", Path, ~" HTTP/1.1"], Login).

page(Server, Page, Login) ->
    Response = get(Server, [~"/shigoto/", Page], Login),
    ?assertEqual({Page, 200}, {Page, ?SERVER:status(Response)}),
    ?SERVER:body(Response).

%% A POST as the board's own buttons send it, with the token of a page.
post(Server, Path, Login) ->
    [<<"shigoto_board_csrf=", Token:43/binary, _/binary>>] = [
        Value
     || {~"set-cookie", <<"shigoto_board_csrf=", _/binary>> = Value} <-
            element(2, get(Server, ~"/shigoto/cron", Login))
    ],
    ?SERVER:request(
        Server,
        [~"POST ", Path, ~" HTTP/1.1"],
        Login ++
            [
                {~"cookie", <<"shigoto_board_csrf=", Token/binary>>},
                {~"x-csrf-token", Token},
                {~"sec-fetch-site", ~"same-origin"},
                {~"content-length", ~"0"}
            ]
    ).

frame(Server, Page, [{Name, Value}]) ->
    Socket = ?SERVER:open(Server, [
        ~"GET /shigoto/sse/",
        Page,
        ~" HTTP/1.1\r\nhost: board.test\r\n",
        Name,
        ~": ",
        Value,
        ~"\r\n\r\n"
    ]),
    {open, Bytes} = ?SERVER:read(Socket, 300),
    ok = gen_tcp:close(Socket),
    ?assertMatch(<<"HTTP/1.1 200", _/binary>>, Bytes),
    Bytes.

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
