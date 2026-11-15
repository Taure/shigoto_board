-module(shigoto_board_test_auth).
-moduledoc """
Auth hooks used as test fixtures: the HTTP basic auth callback from the README,
and one that knows who may do what.
""".

-export([operators_only/1, by_role/2, not_a_callback/0]).

operators_only(Req) ->
    case
        {application:get_env(shigoto_board, test_login), cowboy_req:header(~"authorization", Req)}
    of
        {{ok, {User, Password}}, <<"Basic ", Given/binary>>} when
            is_binary(User), is_binary(Password)
        ->
            Expected = base64:encode(<<User/binary, ":", Password/binary>>),
            same(Given, Expected) orelse challenge();
        _ ->
            challenge()
    end.

-doc """
`test_logins` is a list of `{User, Password, Role}`. An `operator` may do
everything, a `viewer` is marked read-only, an `auditor` is let through to
view and refused every action, and a `pauser` may only pause and resume. Only
the first two are named as a client. It raises for the `authorization` header in `test_hook_fails_for`.
""".
by_role(Req, Attempt) ->
    _ = [
        error(hook_failed)
     || {ok, Authorization} <- [application:get_env(shigoto_board, test_hook_fails_for)],
        cowboy_req:header(~"authorization", Req) =:= Authorization
    ],
    case cowboy_req:header(~"authorization", Req) of
        <<"Basic ", Given/binary>> ->
            case
                [
                    {User, Role}
                 || {<<User/binary>>, <<Password/binary>>, Role} <- logins(),
                    same(Given, base64:encode(<<User/binary, ":", Password/binary>>))
                ]
            of
                [{User, Role}] -> allowed(Role, User, Attempt);
                _ -> challenge()
            end;
        _ ->
            challenge()
    end.

logins() ->
    case application:get_env(shigoto_board, test_logins, []) of
        Logins when is_list(Logins) -> Logins;
        _ -> []
    end.

allowed(operator, User, _Attempt) ->
    {true, #{shigoto_board_client => User}};
allowed(viewer, User, _Attempt) ->
    {true, #{shigoto_board_client => User, shigoto_board_read_only => true}};
allowed(auditor, _User, view) ->
    true;
allowed(pauser, _User, view) ->
    true;
allowed(pauser, _User, {action, Action}) when Action =:= pause_queue; Action =:= resume_queue ->
    true;
allowed(_Role, _User, {action, _Action}) ->
    {false, 403, #{}}.

not_a_callback() ->
    ok.

challenge() ->
    {false, 401, #{~"www-authenticate" => ~"Basic realm=\"shigoto\""}}.

same(A, B) ->
    crypto:hash_equals(crypto:hash(sha256, A), crypto:hash(sha256, B)).
