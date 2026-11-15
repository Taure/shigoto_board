-module(shigoto_board_app).
-moduledoc """
Application entry point.

Starts the supervisor that owns `m:shigoto_board_poller` and registers the
`{stream, ...}` Datastar SSE return-handler with Nova so the per-page live
regions can hold a connection open.

It does not start with an option set to a value the board cannot use; see
`shigoto_board:check_options/0`.
""".
-behaviour(application).

-include_lib("kernel/include/logger.hrl").

-export([start/2, stop/1]).

start(_StartType, _StartArgs) ->
    case shigoto_board:check_options() of
        ok ->
            started(shigoto_board_sup:start_link());
        {error, {invalid_option, Option, Expected} = Invalid} ->
            ?LOG_ERROR(#{
                msg => ~"shigoto_board_refusing_to_start",
                option => Option,
                expected => Expected
            }),
            {error, {shigoto_board_refusing_to_start, Invalid}}
    end.

started({ok, Pid}) ->
    _ = shigoto_board:confirm_secret(),
    ok = shigoto_board_sse:register(),
    {ok, Pid};
started(Other) ->
    Other.

stop(_State) ->
    ok.
