-module(shigoto_board_db_worker).
-moduledoc "The worker of `shigoto_board_db_SUITE`: its args say what a run does.".
-behaviour(shigoto_worker).

-export([perform/1]).

perform(#{~"do" := ~"ok"}) ->
    ok;
perform(#{~"do" := ~"result", ~"value" := Value}) ->
    {ok, #{~"produced" => Value}};
perform(#{~"do" := ~"fail", ~"value" := Value}) ->
    {error, Value}.
