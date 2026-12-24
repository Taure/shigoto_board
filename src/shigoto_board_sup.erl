-module(shigoto_board_sup).
-moduledoc false.
-behaviour(supervisor).

-export([start_link/0]).
-export([init/1]).

-spec start_link() -> supervisor:startlink_ret().
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

-spec init([]) -> {ok, {supervisor:sup_flags(), [supervisor:child_spec()]}}.
init([]) ->
    ok = shigoto_board_confirm:new_table(),
    Poller = #{
        id => shigoto_board_poller,
        start => {shigoto_board_poller, start_link, []}
    },
    {ok, {#{strategy => one_for_one, intensity => 5, period => 10}, [Poller]}}.
