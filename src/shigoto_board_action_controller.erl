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

When Shigoto answers an error or raises, the response is still 200 and also
patches the `#notice` region with what could not be done and why, as far as
that is safe to show: an SQLSTATE, the name of an invalid setting or the tag
of the reason, never its values. The same is logged as
`shigoto_board_action_failed`. A successful action clears the notice.

Nothing from the request is trusted. Every action first passes
`shigoto_board_csrf:verify/1` (403 otherwise); then a queue name must be one of
the queues Shigoto is configured to run (404), a job id must be a positive
integer and no name or value of the query string may hold a control character
(400), or the request is answered without touching Shigoto.
""".

-include_lib("kernel/include/logger.hrl").

-export([pause_queue/1, resume_queue/1, retry/1, cancel/1, redrive/1, redrive_all/1]).

pause_queue(Req) ->
    verified(Req, fun() -> queue_action(Req, ~"pause", fun shigoto:pause_queue/1) end).

resume_queue(Req) ->
    verified(Req, fun() -> queue_action(Req, ~"resume", fun shigoto:resume_queue/1) end).

retry(Req) ->
    verified(Req, fun() -> job_action(Req, ~"retry", fun shigoto:retry/2) end).

cancel(Req) ->
    verified(Req, fun() -> job_action(Req, ~"cancel", fun shigoto:cancel/2) end).

redrive(Req) ->
    verified(Req, fun() -> redrive_job(Req) end).

redrive_all(Req) ->
    verified(Req, fun() ->
        Notice = notice(
            ~"redrive the discarded jobs",
            outcome(fun() ->
                shigoto:retry_by(shigoto_config:pool(), #{state => ~"discarded"})
            end)
        ),
        oneshot(Notice, shigoto_board_page_controller:page_inner(dlq, undefined))
    end).

%% ---------------------------------------------------------------------------
%% internal
%% ---------------------------------------------------------------------------

verified(Req, Action) ->
    case shigoto_board_csrf:verify(Req) of
        ok ->
            try
                Action()
            catch
                error:{shigoto_config, {invalid, Setting, _Value}} when is_atom(Setting) ->
                    Failure = {setting, Setting},
                    ?LOG_ERROR(#{
                        msg => ~"shigoto_board_action_failed",
                        reason => Failure,
                        path => maps:get(path, Req, undefined)
                    }),
                    oneshot([~"Nothing was done: ", why(Failure), ~"."])
            end;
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
            Notice = notice(
                [~"redrive job ", integer_to_binary(Id)],
                outcome(fun() -> shigoto:retry(shigoto_config:pool(), Id) end)
            ),
            oneshot(Notice, shigoto_board_page_controller:page_inner(dlq, undefined));
        error ->
            {status, 400}
    end.

queue_action(Req, Verb, Fun) ->
    case queue(Req) of
        {error, control_character} ->
            {status, 400};
        {ok, Queue} ->
            Notice =
                case outcome(fun() -> Fun(Queue) end) of
                    {failed, {tag, not_found}} ->
                        notice([Verb, ~" queue ", Queue], {failed, not_running});
                    Outcome ->
                        notice([Verb, ~" queue ", Queue], Outcome)
                end,
            oneshot(Notice, shigoto_board_page_controller:page_inner(queues, undefined));
        error ->
            {status, 404}
    end.

job_action(Req, Verb, Fun) ->
    case {job_id(Req), shigoto_board_page_controller:filters_from_qs(cowboy_req:parse_qs(Req))} of
        {{ok, Id}, {ok, Filters}} ->
            Notice = notice(
                [Verb, ~" job ", integer_to_binary(Id)],
                outcome(fun() -> Fun(shigoto_config:pool(), Id) end)
            ),
            oneshot(Notice, shigoto_board_page_controller:page_inner(jobs, Filters));
        _ ->
            {status, 400}
    end.

-type failure() ::
    {sqlstate, binary()} | database | {setting, atom()} | {tag, atom()} | not_running | unknown.

%% What came of asking Shigoto. Nothing it raises reaches Nova, and nothing of
%% a reason but what `failure/1` keeps is logged or shown: a database error's
%% message and detail can quote the row, and a raised reason can hold either.
-spec outcome(fun(() -> term())) -> ok | {failed, failure()}.
outcome(Call) ->
    try Call() of
        ok -> ok;
        {ok, _Done} -> ok;
        {error, Reason} -> {failed, failure(Reason)};
        _Unexpected -> {failed, unknown}
    catch
        _Class:Reason -> {failed, failure(Reason)}
    end.

-spec failure(term()) -> failure().
failure({pgsql_error, #{code := <<Code:5/binary>>}}) ->
    case <<<<C>> || <<C>> <= Code, (C >= $0 andalso C =< $9) orelse (C >= $A andalso C =< $Z)>> of
        Code -> {sqlstate, Code};
        _NotAnSqlstate -> database
    end;
failure({pgsql_error, Fields}) when is_map(Fields) ->
    database;
failure({shigoto_config, {invalid, Setting, _Value}}) when is_atom(Setting) ->
    {setting, Setting};
failure({shigoto_db, {Failed, _Reason}}) when is_atom(Failed) ->
    {tag, Failed};
failure({shigoto_db, Failed}) when is_atom(Failed) ->
    {tag, Failed};
failure(Reason) when is_atom(Reason) ->
    {tag, Reason};
failure(Reason) when is_tuple(Reason), tuple_size(Reason) > 0 ->
    case element(1, Reason) of
        Tag when is_atom(Tag) -> {tag, Tag};
        _NoTag -> unknown
    end;
failure(_Reason) ->
    unknown.

-spec notice(iodata(), ok | {failed, failure()}) -> none | iodata().
notice(_What, ok) ->
    none;
notice(What, {failed, Failure}) ->
    ?LOG_ERROR(#{
        msg => ~"shigoto_board_action_failed",
        action => iolist_to_binary(What),
        reason => Failure
    }),
    [~"Could not ", What, ~": ", why(Failure), ~"."].

-spec why(failure()) -> iodata().
why({sqlstate, Code}) -> [~"the database refused it (SQLSTATE ", Code, ~")"];
why(database) -> ~"the database refused it";
why({setting, Setting}) -> [~"the Shigoto setting ", atom_to_binary(Setting), ~" is invalid"];
why({tag, Tag}) -> [~"Shigoto answered ", atom_to_binary(Tag)];
why(not_running) -> ~"it is not running on this node";
why(unknown) -> ~"it failed for a reason the board does not know".

%% The name arrives percent-encoded in a path segment and is only acted on
%% when it is one of the queues Shigoto is configured to run.
-spec queue(map()) -> {ok, binary()} | {error, control_character} | error.
queue(Req) ->
    try uri_string:percent_decode(binding(~"queue", Req)) of
        Name when is_binary(Name) ->
            case shigoto_board_page_controller:has_control_character(Name) of
                true -> {error, control_character};
                false -> configured_queue(Name)
            end;
        _ ->
            error
    catch
        _:_ -> error
    end.

-spec configured_queue(binary()) -> {ok, binary()} | error.
configured_queue(Name) ->
    case lists:member(Name, shigoto_board:queue_names()) of
        true -> {ok, Name};
        false -> error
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

%% The notice region is patched on every action, so a notice lasts until the
%% next one.
oneshot(Notice, Inner) ->
    respond([
        datastar:patch_elements(shigoto_board_html:notice_html(Notice)),
        datastar:patch_elements(Inner, #{selector => ~"#page", mode => inner})
    ]).

oneshot(Notice) ->
    respond(datastar:patch_elements(shigoto_board_html:notice_html(Notice))).

respond(Frames) ->
    {status, 200, maps:from_list(datastar:sse_headers()), iolist_to_binary(Frames)}.
