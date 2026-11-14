-module(shigoto_board_test_auth).
-moduledoc "The HTTP basic auth callback from the README, used as the test fixture.".

-export([operators_only/1, not_a_callback/0]).

operators_only(Req) ->
    {ok, {User, Password}} = application:get_env(shigoto_board, test_login),
    case cowboy_req:header(~"authorization", Req) of
        <<"Basic ", Given/binary>> ->
            Expected = base64:encode(<<User/binary, ":", Password/binary>>),
            same(Given, Expected) orelse challenge();
        _ ->
            challenge()
    end.

not_a_callback() ->
    ok.

challenge() ->
    {false, 401, #{~"www-authenticate" => ~"Basic realm=\"shigoto\""}}.

same(A, B) ->
    crypto:hash_equals(crypto:hash(sha256, A), crypto:hash(sha256, B)).
