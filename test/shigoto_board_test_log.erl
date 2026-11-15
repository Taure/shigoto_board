-module(shigoto_board_test_log).
-moduledoc """
Keeps what is logged while a test runs out of the console and hands it to the
test: `start/0` in the process that will ask, `events/0` for the reports
logged since, `stop/1` to put the logger back.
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
    ok = logger:add_handler(?HANDLER, ?MODULE, #{config => #{to => self()}}),
    #{primary => Primary, console => Console}.

-spec stop(map()) -> ok.
stop(#{primary := Primary, console := Console}) ->
    ok = logger:remove_handler(?HANDLER),
    ok = logger:set_primary_config(level, Primary),
    _ = [logger:set_handler_config(default, level, Console) || Console =/= undefined],
    _ = events(),
    ok.

-doc "The reports logged since the last call, oldest first, each with its `level`.".
-spec events() -> [map()].
events() ->
    receive
        {?HANDLER, Level, Report} -> [Report#{level => Level} | events()]
    after 0 -> []
    end.

-spec log(logger:log_event(), logger:handler_config()) -> ok.
log(#{level := Level, msg := {report, Report}}, #{config := #{to := Test}}) when
    is_map(Report), is_pid(Test)
->
    Test ! {?HANDLER, Level, Report},
    ok;
log(_Event, _Config) ->
    ok.
