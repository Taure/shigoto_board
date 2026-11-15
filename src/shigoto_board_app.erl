-module(shigoto_board_app).
-moduledoc """
Application entry point.

Starts the supervisor that owns `m:shigoto_board_poller` and registers the
`{stream, ...}` Datastar SSE return-handler with Nova so the per-page live
regions can hold a connection open.
""".
-behaviour(application).

-export([start/2, stop/1]).

start(_StartType, _StartArgs) ->
    case shigoto_board_sup:start_link() of
        {ok, Pid} ->
            _ = shigoto_board:confirm_secret(),
            ok = shigoto_board_sse:register(),
            {ok, Pid};
        Other ->
            Other
    end.

stop(_State) ->
    ok.
