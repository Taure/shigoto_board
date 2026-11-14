-module(shigoto_board_router).
-behaviour(nova_router).

-include_lib("kernel/include/logger.hrl").

-export([routes/1]).

%% All pages, the per-page SSE streams, the queue/job actions and the static
%% assets run on the host's Nova listener under the configured prefix. The
%% /sse/:page route returns {stream, ...}, held open by shigoto_board_sse
%% and fed by shigoto_board_poller (see those modules + novaframework/nova#387). Assets are literal routes, not
%% a wildcard directory: no request data is ever joined onto a path.
routes(_Env) ->
    [
        #{
            prefix => binary_to_list(shigoto_board:prefix()),
            security => security(),
            routes => [
                {"/", fun shigoto_board_page_controller:index/1, #{methods => [get]}},
                {"/queues", fun shigoto_board_page_controller:queues/1, #{methods => [get]}},
                {"/workers", fun shigoto_board_page_controller:workers/1, #{methods => [get]}},
                {"/jobs", fun shigoto_board_page_controller:jobs/1, #{methods => [get]}},
                {"/batches", fun shigoto_board_page_controller:batches/1, #{methods => [get]}},
                {"/cron", fun shigoto_board_page_controller:cron/1, #{methods => [get]}},
                {"/failures", fun shigoto_board_page_controller:failures/1, #{methods => [get]}},
                {"/dlq", fun shigoto_board_page_controller:dlq/1, #{methods => [get]}},
                {"/queues/:queue/pause", fun shigoto_board_action_controller:pause_queue/1, #{
                    methods => [post]
                }},
                {"/queues/:queue/resume", fun shigoto_board_action_controller:resume_queue/1, #{
                    methods => [post]
                }},
                {"/jobs/:id/retry", fun shigoto_board_action_controller:retry/1, #{
                    methods => [post]
                }},
                {"/jobs/:id/cancel", fun shigoto_board_action_controller:cancel/1, #{
                    methods => [post]
                }},
                {"/dlq/redrive-all", fun shigoto_board_action_controller:redrive_all/1, #{
                    methods => [post]
                }},
                {"/dlq/:id/redrive", fun shigoto_board_action_controller:redrive/1, #{
                    methods => [post]
                }},
                {"/sse/:page", fun shigoto_board_sse:stream/1, #{methods => [get]}},
                {"/heartbeat", fun(_) -> {status, 200} end, #{methods => [get]}},
                {"/assets/css/shigoto_board.css", fun shigoto_board_asset_controller:stylesheet/1,
                    #{
                        methods => [get]
                    }},
                {"/assets/js/datastar.js", fun shigoto_board_asset_controller:script/1, #{
                    methods => [get]
                }}
            ]
        }
    ].

%% The board can pause queues and re-run or cancel jobs, so it never mounts
%% without the host having decided who may reach it.
security() ->
    case shigoto_board:auth() of
        {ok, none} ->
            ?LOG_WARNING(#{
                msg => ~"shigoto_board_mounted_without_auth",
                prefix => shigoto_board:prefix()
            }),
            false;
        {ok, {Module, Function}} ->
            fun Module:Function/1;
        {error, Reason} ->
            ?LOG_ERROR(#{
                msg => ~"shigoto_board_refusing_to_mount",
                reason => Reason,
                fix => ~"set {auth, {Module, Function}} or {auth, none} in the shigoto_board env"
            }),
            error({shigoto_board_refusing_to_mount, Reason})
    end.
