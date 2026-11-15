-module(shigoto_board_confirm).
-moduledoc """
The second step of an action that is only done when asked twice.

The first request is answered with a question and a confirmation that is
written into the question's button. Only a second request carrying that
confirmation does the work, so no single request can: the confirmation is a
MAC the board computes, over the CSRF token of the browser that asked, what
it covers and the time it runs out, with a key that never leaves the node. It
is valid for 60 seconds.

The key is the `confirm_secret` application env when the host set one, and
otherwise 32 random bytes made when the node first needs them. A board served
by several nodes behind one address needs `confirm_secret`, the same on each:
without it a confirmation is refused by every node but the one that issued it,
and the board asks again.
""".

-export([issue/2, issue/3, check/2]).

-type scope() :: #{through := pos_integer(), count := pos_integer()}.

-export_type([scope/0]).

-define(SECONDS, 60).
-define(MAC_CHARS, 43).

-doc """
The query string that confirms acting on at most `count` jobs with an id up to
`through`, for the browser that sent `Req`.
""".
-spec issue(map(), scope()) -> binary().
issue(Req, Scope) ->
    issue(Req, Scope, erlang:system_time(second) + ?SECONDS).

-doc "`issue/2` for a confirmation that runs out at `Expires`, in seconds since the epoch.".
-spec issue(map(), scope(), pos_integer()) -> binary().
issue(Req, Scope = #{through := Through, count := Count}, Expires) ->
    <<"confirm=", (mac(Req, Scope, Expires))/binary, "&through=",
        (integer_to_binary(Through))/binary, "&count=", (integer_to_binary(Count))/binary,
        "&expires=", (integer_to_binary(Expires))/binary>>.

-doc """
What the parsed query string of `Req` confirms: `none` when it carries no
confirmation, `{confirmed, Scope}` when it carries one this node issued to
the same browser and that has not run out, `refused` otherwise.
""".
-spec check(map(), [{binary(), binary() | true}]) ->
    none | {confirmed, scope()} | refused.
check(Req, Qs) ->
    case lists:keyfind(~"confirm", 1, Qs) of
        false ->
            none;
        {_, Mac} ->
            case {number(~"through", Qs), number(~"count", Qs), number(~"expires", Qs)} of
                {{ok, Through}, {ok, Count}, {ok, Expires}} when is_binary(Mac) ->
                    Scope = #{through => Through, count => Count},
                    checked(Mac, mac(Req, Scope, Expires), Scope, Expires);
                _ ->
                    refused
            end
    end.

-spec checked(binary(), binary(), scope(), pos_integer()) -> {confirmed, scope()} | refused.
checked(Given, Expected, Scope, Expires) when byte_size(Given) =:= ?MAC_CHARS ->
    case crypto:hash_equals(Given, Expected) andalso Expires >= erlang:system_time(second) of
        true -> {confirmed, Scope};
        false -> refused
    end;
checked(_Given, _Expected, _Scope, _Expires) ->
    refused.

-spec number(binary(), [{binary(), binary() | true}]) -> {ok, pos_integer()} | error.
number(Name, Qs) ->
    case lists:keyfind(Name, 1, Qs) of
        {_, Digits} when is_binary(Digits), byte_size(Digits) >= 1, byte_size(Digits) =< 18 ->
            case <<<<C>> || <<C>> <= Digits, C >= $0, C =< $9>> of
                Digits ->
                    case binary_to_integer(Digits) of
                        0 -> error;
                        Number -> {ok, Number}
                    end;
                _ ->
                    error
            end;
        _ ->
            error
    end.

-spec mac(map(), scope(), pos_integer()) -> binary().
mac(Req, #{through := Through, count := Count}, Expires) ->
    Message = [
        ~"redrive-all|",
        csrf_token(Req),
        $|,
        integer_to_binary(Through),
        $|,
        integer_to_binary(Count),
        $|,
        integer_to_binary(Expires)
    ],
    base64:encode(crypto:mac(hmac, sha256, shigoto_board:confirm_secret(), Message), #{
        mode => urlsafe, padding => false
    }).

-spec csrf_token(map()) -> binary().
csrf_token(Req) ->
    case maps:get(~"x-csrf-token", maps:get(headers, Req, #{}), ~"") of
        Token when is_binary(Token) -> Token;
        _ -> ~""
    end.
