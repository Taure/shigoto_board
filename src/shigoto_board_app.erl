-module(shigoto_board_app).
-moduledoc """
Application entry point.

Starts the supervisor that owns `m:shigoto_board_poller` and registers the
`{stream, ...}` Datastar SSE return-handler with Nova so the per-page live
regions can hold a connection open.

It does not start with an option set to a value the board cannot use (see
`shigoto_board:check_options/0`), or with `{auth, none}` on a node whose Nova
environment is production (see `shigoto_board:auth/1`).
""".
-behaviour(application).

-include_lib("kernel/include/logger.hrl").

-export([start/2, stop/1]).

start(_StartType, _StartArgs) ->
    case usable() of
        ok ->
            started(shigoto_board_sup:start_link());
        {error, {auth_none_in_production, _Environment} = Refused} ->
            ?LOG_ERROR(#{
                msg => ~"shigoto_board_refusing_to_start",
                reason => Refused,
                fix => ~"set {auth, {Module, Function}} in the shigoto_board env"
            }),
            {error, {shigoto_board_refusing_to_start, Refused}};
        {error, {invalid_option, Option, Expected} = Invalid} ->
            ?LOG_ERROR(#{
                msg => ~"shigoto_board_refusing_to_start",
                option => Option,
                expected => Expected
            }),
            {error, {shigoto_board_refusing_to_start, Invalid}}
    end.

%% A missing or unusable `auth` is refused where the routes are built.
-spec usable() ->
    ok | {error, shigoto_board:option_error() | {auth_none_in_production, term()}}.
usable() ->
    case shigoto_board:auth(nova:get_environment()) of
        {error, {auth_none_in_production, _Environment} = Refused} -> {error, Refused};
        _ -> shigoto_board:check_options()
    end.

started({ok, Pid}) ->
    _ = shigoto_board:confirm_secret(),
    ok = shigoto_board_sse:register(),
    {ok, Pid};
started(Other) ->
    Other.

stop(_State) ->
    ok.
