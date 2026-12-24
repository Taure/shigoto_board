-module(shigoto_board_access_tests).
-include_lib("eunit/include/eunit.hrl").

-define(M, shigoto_board_access).

security_test_() ->
    {foreach, fun() -> ok end, fun(_) -> application:unset_env(shigoto_board, security) end, [
        fun unset_refuses/0,
        fun open_is_explicit/0,
        fun callback_is_used/0,
        fun bad_value_refuses/0
    ]}.

unset_refuses() ->
    ?assertMatch({false, 403, _, _}, check(#{})).

open_is_explicit() ->
    application:set_env(shigoto_board, security, open),
    ?assertEqual(false, ?M:security()).

callback_is_used() ->
    application:set_env(shigoto_board, security, {erlang, is_map}),
    ?assert(check(#{})).

bad_value_refuses() ->
    application:set_env(shigoto_board, security, true),
    ?assertMatch({false, 403, _, _}, check(#{})).

check(Req) ->
    case ?M:security() of
        Check when is_function(Check, 1) -> Check(Req)
    end.

req(Headers) ->
    #{headers => Headers}.

same_origin_test_() ->
    [
        ?_assert(?M:same_origin(req(#{~"sec-fetch-site" => ~"same-origin"}))),
        ?_assertNot(?M:same_origin(req(#{~"sec-fetch-site" => ~"cross-site"}))),
        ?_assertNot(?M:same_origin(req(#{~"sec-fetch-site" => ~"same-site"}))),
        ?_assertNot(?M:same_origin(req(#{~"sec-fetch-site" => ~"none"}))),
        ?_assert(
            ?M:same_origin(req(#{~"origin" => ~"https://ops.example", ~"host" => ~"ops.example"}))
        ),
        ?_assert(
            ?M:same_origin(
                req(#{~"origin" => ~"http://localhost:8080", ~"host" => ~"localhost:8080"})
            )
        ),
        ?_assertNot(
            ?M:same_origin(req(#{~"origin" => ~"https://evil.example", ~"host" => ~"ops.example"}))
        ),
        ?_assertNot(
            ?M:same_origin(
                req(#{~"origin" => ~"http://localhost:9999", ~"host" => ~"localhost:8080"})
            )
        ),
        ?_assertNot(?M:same_origin(req(#{~"origin" => ~"null", ~"host" => ~"ops.example"}))),
        ?_assert(?M:same_origin(req(#{})))
    ].
