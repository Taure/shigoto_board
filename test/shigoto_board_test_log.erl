-module(shigoto_board_test_log).
-moduledoc """
Keeps what is logged while a test runs out of the console and hands it to the
test: `start/0`, `events/0` for the reports logged since, from any process,
and `stop/1` to put the logger back. The process that starts it must outlive
the test, as the setup of a fixture does.
""".

-export([start/0, stop/1, events/0]).
-export([log/2]).

-define(HANDLER, shigoto_board_test_log).

-spec start() -> map().
start() ->
    #{level := Primary} = logger:get_primary_config(),
    Console =
        case logger:get_handler_config(default) of
            {ok, #{level := Level}} ->
                ok = logger:set_handler_config(default, level, none),
                Level;
            _ ->
                undefined
        end,
    ok = logger:set_primary_config(level, info),
    _ = ets:new(?HANDLER, [named_table, public, ordered_set]),
    ok = logger:add_handler(?HANDLER, ?MODULE, #{}),
    #{primary => Primary, console => Console}.

-spec stop(map()) -> ok.
stop(#{primary := Primary, console := Console}) ->
    ok = logger:remove_handler(?HANDLER),
    ok = logger:set_primary_config(level, Primary),
    _ = [logger:set_handler_config(default, level, Console) || Console =/= undefined],
    true = ets:delete(?HANDLER),
    ok.

-doc "The reports logged since the last call, oldest first, each with its `level`.".
-spec events() -> [map()].
events() ->
    Logged = ets:tab2list(?HANDLER),
    _ = [ets:delete(?HANDLER, Key) || {Key, _Level, _Report} <- Logged],
    [Report#{level => Level} || {_Key, Level, Report} <- Logged, is_map(Report)].

-spec log(logger:log_event(), logger:handler_config()) -> ok.
log(#{level := Level, msg := {report, Report}}, _Config) when is_map(Report) ->
    try
        true = ets:insert(?HANDLER, {erlang:unique_integer([monotonic]), Level, Report}),
        ok
    catch
        error:badarg -> ok
    end;
log(_Event, _Config) ->
    ok.
