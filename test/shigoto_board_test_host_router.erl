-module(shigoto_board_test_host_router).
-behaviour(nova_router).

-export([routes/1]).

routes(_Env) ->
    [].
