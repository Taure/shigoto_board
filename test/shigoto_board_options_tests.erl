-module(shigoto_board_options_tests).
-include_lib("eunit/include/eunit.hrl").

-define(OPTIONS, [
    prefix,
    refresh_ms,
    max_streams,
    max_streams_per_client,
    max_page,
    stream_lifetime_ms,
    redact,
    redrive_all_max,
    confirm_secret,
    trusted_origins
]).

options_test_() ->
    {foreach,
        fun() ->
            #{level := Level} = logger:get_primary_config(),
            ok = logger:set_primary_config(level, critical),
            application:set_env(shigoto_board, auth, none),
            application:set_env(nova, environment, dev),
            Level
        end,
        fun(Level) ->
            [application:unset_env(shigoto_board, Key) || Key <- [auth | ?OPTIONS]],
            application:unset_env(nova, environment),
            ok = logger:set_primary_config(level, Level)
        end,
        [
            fun a_missing_option_takes_its_default/0,
            fun a_usable_value_is_accepted/0,
            fun an_unusable_value_is_refused_by_name/0,
            fun the_value_of_a_refused_option_is_not_repeated/0
        ]}.

a_missing_option_takes_its_default() ->
    ?assertEqual(ok, shigoto_board:check_options()),
    ?assertMatch([_ | _], shigoto_board_router:routes(dev)).

a_usable_value_is_accepted() ->
    [
        begin
            application:set_env(shigoto_board, Key, Value),
            ?assertEqual({Key, Value, ok}, {Key, Value, shigoto_board:check_options()}),
            application:unset_env(shigoto_board, Key)
        end
     || {Key, Values} <- usable(), Value <- Values
    ].

an_unusable_value_is_refused_by_name() ->
    [
        begin
            application:set_env(shigoto_board, Key, Value),
            ?assertMatch(
                {Key, Value, {error, {invalid_option, Key, <<_/binary>>}}},
                {Key, Value, shigoto_board:check_options()}
            ),
            {error, Invalid} = shigoto_board:check_options(),
            ?assertError(
                {shigoto_board_refusing_to_mount, Invalid}, shigoto_board_router:routes(dev)
            ),
            ?assertEqual(
                {error, {shigoto_board_refusing_to_start, Invalid}},
                shigoto_board_app:start(normal, [])
            ),
            ?assertEqual(undefined, whereis(shigoto_board_sup)),
            application:unset_env(shigoto_board, Key)
        end
     || {Key, Values} <- unusable(), Value <- Values
    ].

the_value_of_a_refused_option_is_not_repeated() ->
    Log = shigoto_board_test_log:start(),
    try
        application:set_env(shigoto_board, confirm_secret, "a secret that was typed as a string"),
        {error, Invalid} = shigoto_board:check_options(),
        ?assertError({shigoto_board_refusing_to_mount, Invalid}, shigoto_board_router:routes(dev)),
        ?assertMatch({error, _}, shigoto_board_app:start(normal, [])),
        Logged = shigoto_board_test_log:events(),
        ?assertMatch(
            [
                #{msg := ~"shigoto_board_refusing_to_mount", option := confirm_secret},
                #{msg := ~"shigoto_board_refusing_to_start", option := confirm_secret}
            ],
            Logged
        ),
        ?assertEqual(
            nomatch,
            string:find(lists:flatten(io_lib:format(~"~0tp", [{Invalid, Logged}])), "typed as")
        )
    after
        shigoto_board_test_log:stop(Log)
    end.

usable() ->
    [
        {prefix, [~"/shigoto", "/jobs", ~"/ops/jobs", ~"", ""]},
        {refresh_ms, [1, 2000, 600000]},
        {max_streams, [0, 1, 50]},
        {max_streams_per_client, [0, 10]},
        {max_page, [1, 400, 100000]},
        {stream_lifetime_ms, [1, 300000]},
        {redact, [
            [],
            [password, ~"token"],
            all,
            {shigoto_board_test_redact, as_is}
        ]},
        {redrive_all_max, [1, 100, 1000]},
        {confirm_secret, [binary:copy(~"k", 32), crypto:strong_rand_bytes(64)]},
        {trusted_origins, [
            [],
            [~"https://ops.example.com"],
            [~"http://ops.example.com:8080", ~"https://[2001:db8::1]:8443"]
        ]}
    ].

unusable() ->
    [
        {prefix, [~"jobs", ~"/jobs/", "jobs/", ~"/", jobs, 7, ~"/jo bs", ~"/jobs\n", [~"/jobs"]]},
        {refresh_ms, [0, -1, "2000", ~"2000", 2000.0, infinity]},
        {max_streams, [-1, "50", 50.0, infinity]},
        {max_streams_per_client, [-1, ~"10", all]},
        {max_page, [0, 100001, 200000, "400"]},
        {stream_lifetime_ms, [0, -5, "300000", infinity]},
        {redact, [
            none,
            false,
            ~"password",
            "password",
            ["password"],
            [~""],
            [password, 7],
            {a, b, c},
            {~"m", ~"f"},
            {shigoto_board_test_redact, no_such_function},
            {shigoto_board_no_such_module, f}
        ]},
        {redrive_all_max, [0, 1001, 5000, "100", 100.0]},
        {confirm_secret, [
            binary:copy(~"k", 31),
            ~"",
            "a secret of more than thirty-two characters",
            a_secret_of_more_than_thirty_two_characters,
            undefined
        ]},
        {trusted_origins, [
            "https://ops.example.com",
            ~"https://ops.example.com",
            ["https://ops.example.com"],
            [~"https://ops.example.com/"],
            [~"https://ops.example.com/path"],
            [~"ops.example.com"],
            [~"https://OPS.example.com"],
            [~"https://"],
            [ops],
            not_a_list
        ]}
    ].
