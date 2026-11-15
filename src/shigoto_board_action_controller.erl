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

"Redrive all" is done in two requests. The first changes nothing: it answers
with a question that says how many jobs it is about, the newest discarded
ones and never more than `redrive_all_max`, and a button that carries a
confirmation of exactly those jobs (`m:shigoto_board_confirm`). The second,
with that confirmation, reads the discarded jobs between the lowest and the
highest id it covers. When they are the jobs the question was about, each
with the runs it had then, it redrives them, one `shigoto:retry/2` each, and
stops at the first job Shigoto fails on. When they are not, because one was
redriven, one ran again or another was discarded in between, it redrives
nothing and says so. A confirmation is acted on once.

The answer says how many jobs were redriven. `shigoto:retry/2` answers `ok`
also for a job it did not move, so the board reads each job again after
asking and counts those that are no longer discarded with the runs they had.
A job someone else redrove in the same moment is counted too.

Nothing from the request is trusted. A request the host's auth hook marked
read-only is answered 403 (`shigoto_board_auth:role/1`). Every action then passes
`shigoto_board_csrf:verify/1` (403 otherwise); then a queue name must be one of
the queues Shigoto is configured to run (404), a job id must be a positive
integer, and the query string of a retry, a cancel and "Redrive all", the
actions that read it, must parse and hold no control character in a name or a
value (400), or the request is answered without touching Shigoto. Pausing or
resuming a queue and redriving one job do not read the query string.

After an action every open live stream asks the host's auth hook about itself
again before its next frame (`shigoto_board_poller:acted/0`).
""".

-include_lib("kernel/include/logger.hrl").

-export([pause_queue/1, resume_queue/1, retry/1, cancel/1, redrive/1, redrive_all/1]).

-define(SCAN_PAGES, 10).

-type answer() :: {status, 400 | 403 | 404} | {status, 200, map(), binary()}.

-spec pause_queue(map()) -> answer().
pause_queue(Req) ->
    verified(Req, fun() -> queue_action(Req, ~"pause", fun shigoto:pause_queue/1) end).

-spec resume_queue(map()) -> answer().
resume_queue(Req) ->
    verified(Req, fun() -> queue_action(Req, ~"resume", fun shigoto:resume_queue/1) end).

-spec retry(map()) -> answer().
retry(Req) ->
    verified(Req, fun() -> job_action(Req, ~"retry", fun shigoto:retry/2) end).

-spec cancel(map()) -> answer().
cancel(Req) ->
    verified(Req, fun() -> job_action(Req, ~"cancel", fun shigoto:cancel/2) end).

-spec redrive(map()) -> answer().
redrive(Req) ->
    verified(Req, fun() -> redrive_job(Req) end).

-spec redrive_all(map()) -> answer().
redrive_all(Req) ->
    verified(Req, fun() ->
        case shigoto_board_page_controller:request_qs(Req) of
            {ok, Qs} ->
                Notice =
                    case shigoto_board_confirm:check(Req, Qs) of
                        none ->
                            redrive_question(Req);
                        {confirmed, Scope} ->
                            redrive_discarded(Scope);
                        spent ->
                            {info,
                                ~"That confirmation was already used. Nothing more was redriven."};
                        refused ->
                            ~"Nothing was redriven: that confirmation is no longer valid. Ask again."
                    end,
                oneshot(Notice, shigoto_board_page_controller:page_inner(dlq, undefined));
            error ->
                {status, 400}
        end
    end).

%% ---------------------------------------------------------------------------
%% internal
%% ---------------------------------------------------------------------------

verified(Req, Action) ->
    case shigoto_board_auth:role(Req) of
        operator ->
            csrf_verified(Req, Action);
        viewer ->
            ?LOG_NOTICE(#{
                msg => ~"shigoto_board_read_only_rejected",
                path => maps:get(path, Req, undefined)
            }),
            {status, 403}
    end.

csrf_verified(Req, Action) ->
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
                    oneshot([~"Nothing was done: ", shigoto_board_failure:why(Failure), ~"."])
            after
                shigoto_board_poller:acted()
            end;
        {error, Reason} ->
            ?LOG_NOTICE(#{
                msg => ~"shigoto_board_csrf_rejected",
                reason => Reason,
                path => maps:get(path, Req, undefined)
            }),
            {status, 403}
    end.

-spec redrive_question(map()) -> shigoto_board_html:notice().
redrive_question(Req) ->
    Max = shigoto_board:redrive_all_max(),
    case discarded(Max + 1, 0) of
        {ok, {_Rows, []}} ->
            {info, ~"There are no discarded jobs to redrive."};
        {ok, {_Rows, Found}} ->
            Batch = [First | _] = first(Max, Found),
            {From, Through} = span(Batch, First),
            Count = length(Batch),
            Jobs = discarded_jobs(Count),
            Question =
                case length(Found) > Max of
                    true ->
                        [
                            ~"There are more than ",
                            integer_to_binary(Max),
                            ~" discarded jobs and one confirmation redrives at most that many. Redrive the newest ",
                            Jobs,
                            ~"?"
                        ];
                    false ->
                        [~"Redrive ", Jobs, ~"?"]
                end,
            Scope = #{
                from => From,
                through => Through,
                count => Count,
                jobs => shigoto_board_confirm:jobs(Batch)
            },
            Url = [
                shigoto_board:prefix(),
                ~"/dlq/redrive-all?",
                shigoto_board_confirm:issue(Req, Scope)
            ],
            {confirm, Question, [~"Redrive ", Jobs], Url};
        {failed, Failure} ->
            failed_notice(~"read the discarded jobs", Failure)
    end.

-spec first(non_neg_integer(), [Job]) -> [Job].
first(Count, [Job | Jobs]) when Count > 0 -> [Job | first(Count - 1, Jobs)];
first(_Count, _Jobs) -> [].

%% The lowest and the highest id among `Jobs` and `Job`.
-spec span([{pos_integer(), integer()}], {pos_integer(), integer()}) ->
    {pos_integer(), pos_integer()}.
span(Jobs, {First, _Runs}) ->
    span(Jobs, First, First).

-spec span([{pos_integer(), integer()}], pos_integer(), pos_integer()) ->
    {pos_integer(), pos_integer()}.
span([{Id, _Runs} | Jobs], Low, High) when Id < Low -> span(Jobs, Id, High);
span([{Id, _Runs} | Jobs], Low, High) when Id > High -> span(Jobs, Low, Id);
span([_Between | Jobs], Low, High) -> span(Jobs, Low, High);
span([], Low, High) -> {Low, High}.

-spec discarded_jobs(non_neg_integer()) -> iodata().
discarded_jobs(1) -> ~"1 discarded job";
discarded_jobs(Count) -> [integer_to_binary(Count), ~" discarded jobs"].

%% Redrives the jobs a confirmation covers when they are still the discarded
%% jobs between its ids, each with the runs it had, and nothing otherwise.
-spec redrive_discarded(shigoto_board_confirm:scope()) -> shigoto_board_html:notice().
redrive_discarded(#{from := From, through := Through, count := Count, jobs := Jobs}) ->
    case discarded_between(From, Through) of
        {ok, Found} ->
            case
                length(Found) =:= Count andalso Count =< shigoto_board:redrive_all_max() andalso
                    shigoto_board_confirm:jobs(Found) =:= Jobs
            of
                true ->
                    redriven_notice(Count, redriven(Found, 0));
                false ->
                    ~"Nothing was redriven: the discarded jobs are not the ones you were asked about any more. Ask again."
            end;
        {failed, Failure} ->
            failed_notice(~"read the discarded jobs", Failure)
    end.

-spec redriven_notice(
    pos_integer(), {non_neg_integer(), ok | {failed, shigoto_board_failure:failure()}}
) ->
    shigoto_board_html:notice().
redriven_notice(Count, {Count, ok}) ->
    {info, [~"Redrove ", discarded_jobs(Count), ~"."]};
redriven_notice(Count, {Done, ok}) ->
    {info, [
        ~"Redrove ",
        integer_to_binary(Done),
        ~" of ",
        discarded_jobs(Count),
        ~": the others were no longer discarded."
    ]};
redriven_notice(Count, {Done, {failed, Failure}}) ->
    Redriven = [~"Redrove ", integer_to_binary(Done), ~" of ", discarded_jobs(Count)],
    ?LOG_ERROR(#{
        msg => ~"shigoto_board_action_failed",
        action => iolist_to_binary([~"redrive ", discarded_jobs(Count)]),
        reason => Failure
    }),
    [Redriven, ~", then stopped: ", shigoto_board_failure:why(Failure), ~"."].

%% How many of `Jobs` left the state they were shown in. `shigoto:retry/2`
%% answers `ok` whether it moved the job or not, so each job is read again.
-spec redriven([{pos_integer(), integer()}], non_neg_integer()) ->
    {non_neg_integer(), ok | {failed, shigoto_board_failure:failure()}}.
redriven([], Done) ->
    {Done, ok};
redriven([{Id, Runs} | Jobs], Done) ->
    case outcome(fun() -> shigoto:retry(shigoto_config:pool(), Id) end) of
        ok ->
            case moved(Id, Runs) of
                true -> redriven(Jobs, Done + 1);
                false -> redriven(Jobs, Done);
                {failed, Failure} -> {Done, {failed, Failure}}
            end;
        {failed, Failure} ->
            {Done, {failed, Failure}}
    end.

-spec moved(pos_integer(), integer()) -> boolean() | {failed, shigoto_board_failure:failure()}.
moved(Id, Runs) ->
    try shigoto:get_job(Id) of
        {ok, #{state := ~"discarded", attempt := Runs}} -> false;
        {ok, #{state := _Other}} -> true;
        {error, not_found} -> false;
        {error, Reason} -> {failed, shigoto_board_failure:reason(Reason)};
        _Unexpected -> {failed, unknown}
    catch
        _Class:Reason -> {failed, shigoto_board_failure:reason(Reason)}
    end.

%% The discarded jobs with an id from `From` to `Through`, newest first. Jobs
%% discarded since the question was asked come before them, so the read goes
%% on for a bounded number of pages until it is past `From`.
-spec discarded_between(pos_integer(), pos_integer()) ->
    {ok, [{pos_integer(), integer()}]} | {failed, shigoto_board_failure:failure()}.
discarded_between(From, Through) ->
    discarded_between(From, Through, shigoto_board:redrive_all_max() + 1, 0, []).

-spec discarded_between(
    pos_integer(), pos_integer(), pos_integer(), non_neg_integer(), [{pos_integer(), integer()}]
) ->
    {ok, [{pos_integer(), integer()}]} | {failed, shigoto_board_failure:failure()}.
discarded_between(_From, _Through, _Limit, ?SCAN_PAGES, _Newer) ->
    {ok, []};
discarded_between(From, Through, Limit, Page, Newer) ->
    case discarded(Limit, Page * Limit) of
        {ok, {Rows, Found}} ->
            Between = [Job || {Id, _Runs} = Job <- Found, Id >= From, Id =< Through],
            Past = [Id || {Id, _Runs} <- Found, Id < From],
            case Rows < Limit orelse Past =/= [] of
                true -> {ok, Newer ++ Between};
                false -> discarded_between(From, Through, Limit, Page + 1, Newer ++ Between)
            end;
        {failed, Failure} ->
            {failed, Failure}
    end.

%% How many rows Shigoto answered, and the id and runs of those that have both.
-spec discarded(pos_integer(), non_neg_integer()) ->
    {ok, {non_neg_integer(), [{pos_integer(), integer()}]}}
    | {failed, shigoto_board_failure:failure()}.
discarded(Limit, Offset) ->
    try
        shigoto_board_failure:read(
            shigoto_dashboard:search_jobs(#{
                state => ~"discarded", limit => Limit, offset => Offset
            })
        )
    of
        {ok, Jobs} when is_list(Jobs) -> {ok, {length(Jobs), ids_and_runs(Jobs)}};
        {ok, _NotAList} -> {failed, unknown};
        {failed, Failure} -> {failed, Failure}
    catch
        _Class:Reason -> {failed, shigoto_board_failure:reason(Reason)}
    end.

-spec ids_and_runs([term()]) -> [{pos_integer(), integer()}].
ids_and_runs([#{id := Id} = Job | Jobs]) when is_integer(Id), Id > 0 ->
    [{Id, runs(Job)} | ids_and_runs(Jobs)];
ids_and_runs([_NoId | Jobs]) ->
    ids_and_runs(Jobs);
ids_and_runs([]) ->
    [].

-spec runs(map()) -> integer().
runs(#{attempt := Runs}) when is_integer(Runs) -> Runs;
runs(_Job) -> 0.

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
    case {job_id(Req), shigoto_board_page_controller:filters_from_request(Req)} of
        {{ok, Id}, {ok, Filters}} ->
            Notice = notice(
                [Verb, ~" job ", integer_to_binary(Id)],
                outcome(fun() -> Fun(shigoto_config:pool(), Id) end)
            ),
            oneshot(Notice, shigoto_board_page_controller:page_inner(jobs, Filters));
        _ ->
            {status, 400}
    end.

%% What came of asking Shigoto. Nothing it raises reaches Nova, and nothing of
%% a reason but what `shigoto_board_failure:reason/1` keeps is logged or shown.
-spec outcome(fun(() -> term())) -> ok | {failed, shigoto_board_failure:failure()}.
outcome(Call) ->
    try Call() of
        ok -> ok;
        {ok, _Done} -> ok;
        {error, Reason} -> {failed, shigoto_board_failure:reason(Reason)};
        _Unexpected -> {failed, unknown}
    catch
        _Class:Reason -> {failed, shigoto_board_failure:reason(Reason)}
    end.

-spec notice(iodata(), ok | {failed, shigoto_board_failure:failure()}) -> none | iodata().
notice(_What, ok) ->
    none;
notice(What, {failed, Failure}) ->
    failed_notice(What, Failure).

-spec failed_notice(iodata(), shigoto_board_failure:failure()) -> iodata().
failed_notice(What, Failure) ->
    ?LOG_ERROR(#{
        msg => ~"shigoto_board_action_failed",
        action => iolist_to_binary(What),
        reason => Failure
    }),
    [~"Could not ", What, ~": ", shigoto_board_failure:why(Failure), ~"."].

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
    Headers = (maps:from_list(datastar:sse_headers()))#{~"cache-control" => ~"no-store"},
    {status, 200, Headers, iolist_to_binary(Frames)}.
