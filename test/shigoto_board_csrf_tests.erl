-module(shigoto_board_csrf_tests).
-include_lib("eunit/include/eunit.hrl").

-define(M, shigoto_board_csrf).
-define(SERVER, shigoto_board_test_server).
-define(TOKEN, ~"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMN-_0").

%% ---------------------------------------------------------------------------
%% token/1
%% ---------------------------------------------------------------------------

token_test_() ->
    {setup, fun() -> application:set_env(shigoto_board, prefix, ~"/shigoto") end,
        fun(_) -> application:unset_env(shigoto_board, prefix) end, [
            fun issues_a_random_token_with_a_scoped_cookie/0,
            fun reuses_a_well_formed_cookie/0,
            fun replaces_a_malformed_cookie/0,
            fun marks_the_cookie_secure_over_https/0
        ]}.

issues_a_random_token_with_a_scoped_cookie() ->
    {Token, Req} = ?M:token(req([])),
    {Other, _} = ?M:token(req([])),
    ?assertEqual(43, byte_size(Token)),
    ?assertNotEqual(Token, Other),
    Cookie = set_cookie(Req),
    ?assertMatch(<<"shigoto_board_csrf=", Token:43/binary, _/binary>>, Cookie),
    ?assert(has(Cookie, ~"; Path=/shigoto")),
    ?assert(has(Cookie, ~"; HttpOnly")),
    ?assert(has(Cookie, ~"; SameSite=Strict")),
    ?assertNot(has(Cookie, ~"; Secure")),
    ?assertNot(has(Cookie, ~"Domain")).

reuses_a_well_formed_cookie() ->
    Req = req([{~"cookie", <<"a=b; shigoto_board_csrf=", ?TOKEN/binary>>}]),
    ?assertEqual({?TOKEN, Req}, ?M:token(Req)).

replaces_a_malformed_cookie() ->
    [
        begin
            {Token, Req} = ?M:token(req([{~"cookie", Header}])),
            ?assertEqual({Header, 43}, {Header, byte_size(Token)}),
            ?assertMatch(#{resp_cookies := #{~"shigoto_board_csrf" := _}}, Req)
        end
     || Header <- [
            ~"shigoto_board_csrf=short",
            <<"shigoto_board_csrf=", (binary:copy(~"<", 43))/binary>>,
            <<"shigoto_board_csrf=", ?TOKEN/binary, "x">>,
            ~"shigoto_board_csrf=",
            ~"=;;=\x00"
        ]
    ].

marks_the_cookie_secure_over_https() ->
    {_, Tls} = ?M:token((req([]))#{scheme => ~"https"}),
    {_, Proxied} = ?M:token(req([{~"x-forwarded-proto", ~"https"}])),
    ?assert(has(set_cookie(Tls), ~"; Secure")),
    ?assert(has(set_cookie(Proxied), ~"; Secure")).

%% ---------------------------------------------------------------------------
%% verify/1
%% ---------------------------------------------------------------------------

verify_test_() ->
    {foreach, fun() -> ok end, fun(_) -> application:unset_env(shigoto_board, trusted_origins) end,
        [
            {Name, fun() -> ?assertEqual(Expected, ?M:verify(req(Headers))) end}
         || {Name, Expected, Headers} <- verify_cases()
        ] ++
            [
                fun trusted_origin_is_accepted/0,
                fun http2_request_without_host_header/0,
                fun origin_and_host_compare_as_host_and_port/0,
                fun hostile_headers_never_crash/0
            ]}.

verify_cases() ->
    Token = [{~"cookie", <<"shigoto_board_csrf=", ?TOKEN/binary>>}, {~"x-csrf-token", ?TOKEN}],
    [
        {"fetch metadata same-origin with token", ok, [{~"sec-fetch-site", ~"same-origin"} | Token]},
        {"matching origin with token", ok, [{~"origin", ~"http://board.test"} | Token]},
        {"origin match ignores case", ok, [{~"origin", ~"https://BOARD.test"} | Token]},
        {"fetch metadata wins over a matching origin", {error, cross_site}, [
            {~"sec-fetch-site", ~"cross-site"}, {~"origin", ~"http://board.test"} | Token
        ]},
        {"same-site is not same-origin", {error, cross_site}, [
            {~"sec-fetch-site", ~"same-site"} | Token
        ]},
        {"navigation is refused", {error, cross_site}, [{~"sec-fetch-site", ~"none"} | Token]},
        {"other origin", {error, origin_mismatch}, [{~"origin", ~"https://evil.test"} | Token]},
        {"other port", {error, origin_mismatch}, [{~"origin", ~"http://board.test:8080"} | Token]},
        {"host as a prefix of the origin", {error, origin_mismatch}, [
            {~"origin", ~"http://board.test.evil.test"} | Token
        ]},
        {"opaque origin", {error, origin_mismatch}, [{~"origin", ~"null"} | Token]},
        {"empty origin", {error, origin_mismatch}, [{~"origin", ~""} | Token]},
        {"neither header", {error, origin_missing}, Token},
        {"no cookie", {error, token_missing}, [
            {~"sec-fetch-site", ~"same-origin"}, {~"x-csrf-token", ?TOKEN}
        ]},
        {"no header", {error, token_missing}, [
            {~"sec-fetch-site", ~"same-origin"},
            {~"cookie", <<"shigoto_board_csrf=", ?TOKEN/binary>>}
        ]},
        {"nothing at all", {error, origin_missing}, []},
        {"different token", {error, token_mismatch}, [
            {~"sec-fetch-site", ~"same-origin"},
            {~"cookie", <<"shigoto_board_csrf=", ?TOKEN/binary>>},
            {~"x-csrf-token", binary:copy(~"A", 43)}
        ]},
        {"token of another length", {error, token_mismatch}, [
            {~"sec-fetch-site", ~"same-origin"},
            {~"cookie", <<"shigoto_board_csrf=", ?TOKEN/binary>>},
            {~"x-csrf-token", ~"abc"}
        ]},
        {"empty cookie and empty header do not match", {error, token_missing}, [
            {~"sec-fetch-site", ~"same-origin"},
            {~"cookie", ~"shigoto_board_csrf="},
            {~"x-csrf-token", ~""}
        ]}
    ].

trusted_origin_is_accepted() ->
    Token = [{~"cookie", <<"shigoto_board_csrf=", ?TOKEN/binary>>}, {~"x-csrf-token", ?TOKEN}],
    Headers = [{~"origin", ~"http://ops.example.com"} | Token],
    ?assertEqual({error, origin_mismatch}, ?M:verify(req(Headers))),
    application:set_env(shigoto_board, trusted_origins, [~"http://ops.example.com"]),
    ?assertEqual(ok, ?M:verify(req(Headers))),
    ?assertEqual(
        {error, origin_mismatch},
        ?M:verify(req([{~"origin", ~"http://ops.example.com.evil.test"} | Token]))
    ),
    application:set_env(shigoto_board, trusted_origins, not_a_list),
    ?assertEqual({error, origin_mismatch}, ?M:verify(req(Headers))).

http2_request_without_host_header() ->
    Token = [{~"cookie", <<"shigoto_board_csrf=", ?TOKEN/binary>>}, {~"x-csrf-token", ?TOKEN}],
    Req = fun(Origin, Port) ->
        (without_host([{~"origin", Origin} | Token]))#{host => ~"board.test", port => Port}
    end,
    ?assertEqual(ok, ?M:verify(Req(~"https://board.test", 443))),
    ?assertEqual(ok, ?M:verify(Req(~"https://board.test:8443", 8443))),
    ?assertEqual({error, origin_mismatch}, ?M:verify(Req(~"https://board.test", 8443))),
    ?assertEqual({error, origin_mismatch}, ?M:verify(Req(~"https://evil.test", 443))),
    ?assertEqual({error, origin_mismatch}, ?M:verify(without_host([{~"origin", ~"x"} | Token]))).

%% Browsers leave a default port out of `Origin`; a Host header or an HTTP/2
%% authority may name it.
origin_and_host_compare_as_host_and_port() ->
    Token = [{~"cookie", <<"shigoto_board_csrf=", ?TOKEN/binary>>}, {~"x-csrf-token", ?TOKEN}],
    Http1 = fun(Origin, Host) -> req([{~"origin", Origin}, {~"host", Host} | Token]) end,
    Http2 = fun(Origin, Host, Port) ->
        (without_host([{~"origin", Origin} | Token]))#{host => Host, port => Port}
    end,
    [
        ?assertEqual({Origin, Host, ok}, {Origin, Host, ?M:verify(Http1(Origin, Host))})
     || {Origin, Host} <- [
            {~"http://board.test", ~"board.test:80"},
            {~"https://board.test", ~"board.test:443"},
            {~"https://board.test", ~"BOARD.TEST:443"},
            {~"http://[::1]:8080", ~"[::1]:8080"},
            {~"http://[2001:db8::1]", ~"[2001:DB8::1]"},
            {~"https://[2001:db8::1]", ~"[2001:db8::1]:443"}
        ]
    ],
    [
        ?assertEqual(
            {Origin, Host, {error, origin_mismatch}}, {Origin, Host, ?M:verify(Http1(Origin, Host))}
        )
     || {Origin, Host} <- [
            {~"http://board.test", ~"board.test:443"},
            {~"https://board.test", ~"board.test:80"},
            {~"http://board.test:8080", ~"board.test"},
            {~"http://[::1]:8080", ~"[::1]:8081"},
            {~"http://[::1]", ~"[::2]"},
            {~"http://board.test/", ~"board.test"},
            {~"http://user@board.test", ~"board.test"},
            {~"null", ~"board.test"}
        ]
    ],
    ?assertEqual(ok, ?M:verify(Http2(~"https://[::1]:8443", ~"[::1]", 8443))),
    ?assertEqual(ok, ?M:verify(Http2(~"https://board.test", ~"Board.Test", 443))),
    ?assertEqual(
        {error, origin_mismatch}, ?M:verify(Http2(~"http://board.test", ~"board.test", 443))
    ),
    ?assertEqual({error, origin_mismatch}, ?M:verify(Http2(~"null", ~"board.test", 443))),
    ?assertEqual({error, origin_mismatch}, ?M:verify(Http2(~"null", undefined, undefined))),
    ?assertEqual(
        {error, origin_mismatch},
        ?M:verify(
            (without_host([{~"origin", ~"https://board.test"} | Token]))#{
                headers := #{
                    ~"x-forwarded-host" => ~"board.test", ~"origin" => ~"https://board.test"
                }
            }
        )
    ).

hostile_headers_never_crash() ->
    [
        ?assertMatch({error, _}, ?M:verify(req([{Name, Value}])))
     || Name <- [~"origin", ~"sec-fetch-site", ~"cookie", ~"x-csrf-token", ~"host"],
        Value <- [<<255, 254>>, ~"", binary:copy(~"a", 100000), <<0>>, ~"=;;=", ~"http://"]
    ],
    ?assertEqual({error, origin_missing}, ?M:verify(maps:without([headers], req([])))).

%% ---------------------------------------------------------------------------
%% over HTTP
%% ---------------------------------------------------------------------------

http_test_() ->
    {setup, fun() -> ?SERVER:start([{prefix, ~"/shigoto"}, {auth, none}]) end, fun ?SERVER:stop/1,
        fun(Server) ->
            [
                {"a page sets the cookie and carries the token", fun() -> page_token(Server) end},
                {"a page reuses the cookie it is sent", fun() -> page_reuse(Server) end},
                {"every action works with the page's token", fun() -> accepted(Server) end},
                {"every action refuses a forged request", fun() -> refused(Server) end}
            ]
        end}.

page_token(Server) ->
    Response = ?SERVER:request(Server, ~"GET /shigoto/queues HTTP/1.1"),
    [<<"shigoto_board_csrf=", Token:43/binary, "; ", _/binary>> = Cookie] = issued(Response),
    ?assert(has(Cookie, ~"Path=/shigoto")),
    ?assert(has(Cookie, ~"HttpOnly")),
    ?assert(has(Cookie, ~"SameSite=Strict")),
    ?assert(has(?SERVER:body(Response), <<"<body data-board-csrf=\"", Token/binary, "\">">>)),
    ?assertEqual(200, ?SERVER:status(Response)),
    ?assertNotEqual(undefined, ?SERVER:header(~"content-security-policy", Response)).

page_reuse(Server) ->
    Response = ?SERVER:request(Server, ~"GET /shigoto/ HTTP/1.1", [
        {~"cookie", <<"shigoto_board_csrf=", ?TOKEN/binary>>}
    ]),
    ?assertEqual([], issued(Response)),
    ?assert(has(?SERVER:body(Response), <<"data-board-csrf=\"", ?TOKEN/binary, "\"">>)).

accepted(Server) ->
    Page = ?SERVER:request(Server, ~"GET /shigoto/queues HTTP/1.1"),
    [<<"shigoto_board_csrf=", Token:43/binary, _/binary>>] = issued(Page),
    Headers = [
        {~"cookie", <<"shigoto_board_csrf=", Token/binary>>},
        {~"x-csrf-token", Token},
        {~"sec-fetch-site", ~"same-origin"},
        {~"content-length", ~"0"}
    ],
    stunt:reset(shigoto),
    [
        ?assertEqual({Path, 200}, {Path, ?SERVER:status(post(Server, Path, Headers))})
     || Path <- action_paths()
    ],
    ?assertEqual(1, stunt:num_calls(shigoto, pause_queue, [~"default"])),
    ?assertEqual(1, stunt:num_calls(shigoto, resume_queue, [~"default"])),
    ?assertEqual(2, stunt:num_calls(shigoto, retry, [test_pool, 7])),
    ?assertEqual(1, stunt:num_calls(shigoto, cancel, [test_pool, 7])).

refused(Server) ->
    Cookie = {~"cookie", <<"shigoto_board_csrf=", ?TOKEN/binary>>},
    Length = {~"content-length", ~"0"},
    Forgeries = [
        [Length],
        [Length, Cookie],
        [Length, Cookie, {~"origin", ~"https://evil.test"}],
        [Length, Cookie, {~"origin", ~"http://board.test"}],
        [Length, Cookie, {~"sec-fetch-site", ~"same-origin"}],
        [Length, Cookie, {~"x-csrf-token", ?TOKEN}],
        [Length, Cookie, {~"x-csrf-token", ?TOKEN}, {~"sec-fetch-site", ~"cross-site"}],
        [Length, Cookie, {~"x-csrf-token", ?TOKEN}, {~"origin", ~"https://evil.test"}],
        [Length, {~"x-csrf-token", ?TOKEN}, {~"sec-fetch-site", ~"same-origin"}],
        [
            Length,
            Cookie,
            {~"x-csrf-token", binary:copy(~"A", 43)},
            {~"sec-fetch-site", ~"same-origin"}
        ]
    ],
    stunt:reset(shigoto),
    [
        ?assertEqual(
            {Path, Headers, 403}, {Path, Headers, ?SERVER:status(post(Server, Path, Headers))}
        )
     || Path <- action_paths(), Headers <- Forgeries
    ],
    ?assertEqual(0, length(stunt:history(shigoto))).

action_paths() ->
    [
        ~"/shigoto/queues/default/pause",
        ~"/shigoto/queues/default/resume",
        ~"/shigoto/jobs/7/retry",
        ~"/shigoto/jobs/7/cancel",
        ~"/shigoto/dlq/7/redrive",
        ~"/shigoto/dlq/redrive-all"
    ].

%% Nova adds a session cookie of its own to the same response.
issued({_Status, Headers, _Body}) ->
    [Value || {~"set-cookie", <<"shigoto_board_csrf=", _/binary>> = Value} <- Headers].

post(Server, Path, Headers) ->
    ?SERVER:request(Server, [~"POST ", Path, ~" HTTP/1.1"], Headers).

req(Headers) ->
    #{headers => maps:merge(#{~"host" => ~"board.test"}, maps:from_list(Headers))}.

without_host(Headers) ->
    #{headers => maps:from_list(Headers)}.

set_cookie(#{resp_cookies := #{~"shigoto_board_csrf" := Cookie}}) ->
    iolist_to_binary(Cookie).

has(Bin, Needle) ->
    binary:match(Bin, Needle) =/= nomatch.
