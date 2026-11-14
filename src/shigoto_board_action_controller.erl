-module(shigoto_board_action_controller).
-moduledoc """
POST handlers for the board's controls (pause/resume a queue, retry/cancel a
job, redrive discarded jobs).

Each mutates Shigoto and returns a one-shot Datastar response: a normal
`{status, 200, ...}` reply whose body is an SSE-framed patch of the `#page`
region. Nova's built-in `handle_status` sends it, so the clicking client sees
the change immediately; other open clients converge on the next SSE poll. The
job actions carry the current filter/page as query params so the repaint shows
the same slice the user was looking at.

Nothing from the request is trusted. Every action first passes
`shigoto_board_csrf:verify/1` (403 otherwise); then a queue name must be one of
the queues Shigoto is configured to run and a job id must be a positive
integer, or the request is answered without touching Shigoto.
""".

-include_lib("kernel/include/logger.hrl").

-export([pause_queue/1, resume_queue/1, retry/1, cancel/1, redrive/1, redrive_all/1]).

pause_queue(Req) ->
    verified(Req, fun() -> queue_action(Req, fun shigoto:pause_queue/1) end).

resume_queue(Req) ->
    verified(Req, fun() -> queue_action(Req, fun shigoto:resume_queue/1) end).

retry(Req) ->
    verified(Req, fun() -> job_action(Req, fun shigoto:retry/2) end).

cancel(Req) ->
    verified(Req, fun() -> job_action(Req, fun shigoto:cancel/2) end).

redrive(Req) ->
    verified(Req, fun() -> redrive_job(Req) end).

redrive_all(Req) ->
    verified(Req, fun() ->
        _ = shigoto:retry_by(shigoto_config:pool(), #{state => ~"discarded"}),
        oneshot(shigoto_board_page_controller:page_inner(dlq, undefined))
    end).

%% ---------------------------------------------------------------------------
%% internal
%% ---------------------------------------------------------------------------

verified(Req, Action) ->
    case shigoto_board_csrf:verify(Req) of
        ok ->
            Action();
        {error, Reason} ->
            ?LOG_NOTICE(#{
                msg => ~"shigoto_board_csrf_rejected",
                reason => Reason,
                path => maps:get(path, Req, undefined)
            }),
            {status, 403}
    end.

redrive_job(Req) ->
    case job_id(Req) of
        {ok, Id} ->
            _ = shigoto:retry(shigoto_config:pool(), Id),
            oneshot(shigoto_board_page_controller:page_inner(dlq, undefined));
        error ->
            {status, 400}
    end.

queue_action(Req, Fun) ->
    case queue(Req) of
        {ok, Queue} ->
            _ = Fun(Queue),
            oneshot(shigoto_board_page_controller:page_inner(queues, undefined));
        error ->
            {status, 404}
    end.

job_action(Req, Fun) ->
    case job_id(Req) of
        {ok, Id} ->
            _ = Fun(shigoto_config:pool(), Id),
            Filters = shigoto_board_page_controller:filters_from_qs(cowboy_req:parse_qs(Req)),
            oneshot(shigoto_board_page_controller:page_inner(jobs, Filters));
        error ->
            {status, 400}
    end.

%% The name arrives percent-encoded in a path segment and is only acted on
%% when it is one of the queues Shigoto is configured to run.
-spec queue(map()) -> {ok, binary()} | error.
queue(Req) ->
    try uri_string:percent_decode(binding(~"queue", Req)) of
        Name when is_binary(Name) ->
            case lists:member(Name, shigoto_board:queue_names()) of
                true -> {ok, Name};
                false -> error
            end;
        _ ->
            error
    catch
        _:_ -> error
    end.

-spec job_id(map()) -> {ok, pos_integer()} | error.
job_id(Req) ->
    Id = binding(~"id", Req),
    Digits = <<<<C>> || <<C>> <= Id, C >= $0, C =< $9>>,
    case Digits =:= Id andalso byte_size(Id) >= 1 andalso byte_size(Id) =< 18 of
        true ->
            case binary_to_integer(Id) of
                0 -> error;
                N -> {ok, N}
            end;
        false ->
            error
    end.

-spec binding(binary(), map()) -> binary().
binding(Key, Req) ->
    case maps:get(Key, maps:get(bindings, Req, #{}), ~"") of
        Value when is_binary(Value) -> Value;
        _ -> ~""
    end.

oneshot(Inner) ->
    Frame = datastar:patch_elements(Inner, #{selector => ~"#page", mode => inner}),
    {status, 200, maps:from_list(datastar:sse_headers()), iolist_to_binary(Frame)}.
