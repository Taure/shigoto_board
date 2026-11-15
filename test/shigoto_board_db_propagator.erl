-module(shigoto_board_db_propagator).
-moduledoc """
The propagator of `shigoto_board_db_SUITE`: every job inserted carries the
`carrier` setting of `shigoto_board_db_SUITE` as its `traceparent`.
""".
-behaviour(shigoto_propagator).

-export([inject/0, attach/1, detach/1]).

inject() ->
    case application:get_env(shigoto_board_db_SUITE, carrier) of
        {ok, <<Carrier/binary>>} -> #{~"traceparent" => Carrier};
        _ -> #{}
    end.

attach(_Carrier) ->
    undefined.

detach(_Previous) ->
    ok.
