-module(shigoto_board_page_controller).
-moduledoc """
Nova controllers for the board pages.

Each page server-renders the full shell (`shigoto_board_html:page/4`) with a
first-paint snapshot and a `data-init` stream path; the stream
(`shigoto_board_sse`) then repaints the live region. `page_inner/2` is the
single place that maps a page to its data + HTML, so the first paint and the
live patches always agree. Cron is a static page (no stream).
""".

-export([
    index/1,
    queues/1,
    workers/1,
    jobs/1,
    batches/1,
    cron/1,
    failures/1,
    dlq/1,
    page_inner/2,
    page_atom/1,
    filters_from_qs/1,
    has_control_character/1
]).

-define(PAGE_SIZE, 25).
-define(MAX_PAGE, 100000).
-define(MAX_FILTER_BYTES, 255).
-define(STATES, [
    ~"available", ~"executing", ~"retryable", ~"completed", ~"discarded", ~"cancelled"
]).

%% ---------------------------------------------------------------------------
%% controllers
%% ---------------------------------------------------------------------------

index(Req) ->
    full(Req, ~"", stream_path(~"overview"), page_inner(overview, undefined)).

queues(Req) ->
    full(Req, ~"queues", stream_path(~"queues"), page_inner(queues, undefined)).

workers(Req) ->
    full(Req, ~"workers", stream_path(~"workers"), page_inner(workers, undefined)).

batches(Req) ->
    full(Req, ~"batches", stream_path(~"batches"), page_inner(batches, undefined)).

failures(Req) ->
    full(Req, ~"failures", stream_path(~"failures"), page_inner(failures, undefined)).

dlq(Req) ->
    full(Req, ~"dlq", stream_path(~"dlq"), page_inner(dlq, undefined)).

cron(Req) ->
    %% Static page - cron entries are config, not runtime state.
    full(Req, ~"cron", none, page_inner(cron, undefined)).

jobs(Req) ->
    case filters_from_qs(cowboy_req:parse_qs(Req)) of
        {ok, Filters} ->
            full(Req, ~"jobs", jobs_stream_path(Filters), page_inner(jobs, Filters));
        {error, control_character} ->
            {status, 400}
    end.

%% ---------------------------------------------------------------------------
%% shared render dispatch
%% ---------------------------------------------------------------------------

-doc """
Map a page to its freshly-gathered data, rendered to the live region inner.

Shigoto raises `{shigoto_config, {invalid, Setting, Value}}` where it reads a
setting it cannot use. The region then names the setting instead of the page
failing.
""".
-spec page_inner(atom(), term()) -> iodata().
page_inner(Page, Filters) ->
    try
        inner(Page, Filters)
    catch
        error:{shigoto_config, {invalid, Setting, _Value}} when is_atom(Setting) ->
            shigoto_board_html:invalid_setting_html(Setting)
    end.

-spec inner(atom(), term()) -> iodata().
inner(overview, _) ->
    Counts = ok_map(shigoto_dashboard:job_counts()),
    Queues = ok_list(shigoto_dashboard:queue_stats()),
    Workers = ok_list(shigoto_dashboard:worker_stats()),
    Stale = ok_list(shigoto_dashboard:stale_jobs()),
    shigoto_board_html:overview_html(Counts, Queues, Workers, length(Stale));
inner(queues, _) ->
    shigoto_board_html:queues_html(ok_list(shigoto_dashboard:queue_stats()));
inner(workers, _) ->
    shigoto_board_html:workers_html(ok_list(shigoto_dashboard:worker_stats()));
inner(batches, _) ->
    shigoto_board_html:batches_html(ok_list(shigoto_dashboard:batch_stats()));
inner(failures, _) ->
    shigoto_board_html:failures_html(ok_list(shigoto_dashboard:stale_jobs()));
inner(dlq, _) ->
    Discarded = ok_list(
        shigoto_dashboard:search_jobs(#{state => ~"discarded", limit => ?PAGE_SIZE})
    ),
    shigoto_board_html:dlq_html(Discarded);
inner(cron, _) ->
    shigoto_board_html:cron_html(shigoto_config:cron_entries());
inner(jobs, Filters) when is_map(Filters) ->
    Jobs = ok_list(shigoto_dashboard:search_jobs(search_map(Filters))),
    shigoto_board_html:jobs_html(Jobs, Filters).

-doc "Binary page name (from a route binding) to its page atom.".
-spec page_atom(binary()) -> atom().
page_atom(~"overview") -> overview;
page_atom(~"queues") -> queues;
page_atom(~"workers") -> workers;
page_atom(~"jobs") -> jobs;
page_atom(~"batches") -> batches;
page_atom(~"cron") -> cron;
page_atom(~"failures") -> failures;
page_atom(~"dlq") -> dlq;
page_atom(_) -> overview.

%% ---------------------------------------------------------------------------
%% jobs filters <-> query string
%% ---------------------------------------------------------------------------

-doc """
Parse the jobs filter/page state from a parsed query string.

A query string with a control character (a byte below 0x20, or 0x7F) in any
name or value is refused, known parameter or not: nothing of it is rendered.
""".
-spec filters_from_qs([{binary(), binary() | true}]) ->
    {ok, map()} | {error, control_character}.
filters_from_qs(Qs) ->
    case [Pair || Pair <- Qs, has_control_character(Pair)] of
        [] ->
            {ok, #{
                filter_state => state_filter(qs_val(~"state", Qs)),
                filter_queue => text_filter(qs_val(~"queue", Qs)),
                filter_worker => text_filter(qs_val(~"worker", Qs)),
                page => qs_page(Qs)
            }};
        _ ->
            {error, control_character}
    end.

-doc "Whether `Value` holds a byte below 0x20, or 0x7F.".
-spec has_control_character(binary() | true | {binary(), binary() | true}) -> boolean().
has_control_character({Name, Value}) ->
    has_control_character(Name) orelse has_control_character(Value);
has_control_character(true) ->
    false;
has_control_character(Value) when is_binary(Value) ->
    <<<<Byte>> || <<Byte>> <= Value, Byte < 16#20 orelse Byte =:= 16#7F>> =/= <<>>.

state_filter(State) ->
    case lists:member(State, ?STATES) of
        true -> State;
        false -> ~""
    end.

%% Free-text filters only ever reach a bound SQL parameter, but they are echoed
%% into the page and the stream URL, so oversized or non-UTF-8 input is dropped.
text_filter(Value) when is_binary(Value), byte_size(Value) =< ?MAX_FILTER_BYTES ->
    case unicode:characters_to_binary(Value) of
        Value -> Value;
        _ -> ~""
    end;
text_filter(_) ->
    ~"".

search_map(Filters) ->
    Page = page_of(Filters),
    Base = #{limit => ?PAGE_SIZE, offset => (Page - 1) * ?PAGE_SIZE},
    with_filter(
        state,
        maps:get(filter_state, Filters, ~""),
        with_filter(
            queue,
            maps:get(filter_queue, Filters, ~""),
            with_filter(worker, maps:get(filter_worker, Filters, ~""), Base)
        )
    ).

with_filter(_Key, ~"", Map) -> Map;
with_filter(Key, Value, Map) -> Map#{Key => Value}.

qs_val(Key, Qs) ->
    case proplists:get_value(Key, Qs) of
        undefined -> ~"";
        true -> ~"";
        V -> V
    end.

qs_page(Qs) ->
    case proplists:get_value(~"page", Qs) of
        V when is_binary(V), byte_size(V) =< 6 ->
            try
                min(?MAX_PAGE, max(1, binary_to_integer(V)))
            catch
                _:_ -> 1
            end;
        _ ->
            1
    end.

page_of(Filters) ->
    case maps:get(page, Filters, 1) of
        P when is_integer(P), P > 0 -> P;
        _ -> 1
    end.

%% ---------------------------------------------------------------------------
%% internal
%% ---------------------------------------------------------------------------

%% The fifth element hands Nova the request that carries the CSRF cookie.
full(Req0, Active, StreamPath, Inner) ->
    {Token, Req} = shigoto_board_csrf:token(Req0),
    Body = shigoto_board_html:page(Active, StreamPath, Inner, Token),
    {status, 200, shigoto_board_html:csp_headers(), iolist_to_binary(Body), Req}.

stream_path(Page) ->
    <<(shigoto_board:prefix())/binary, "/sse/", Page/binary>>.

jobs_stream_path(Filters) ->
    <<(stream_path(~"jobs"))/binary, (filters_to_qs(Filters))/binary>>.

filters_to_qs(Filters) ->
    Pairs =
        qs_pair(~"state", bin_field(filter_state, Filters)) ++
            qs_pair(~"queue", bin_field(filter_queue, Filters)) ++
            qs_pair(~"worker", bin_field(filter_worker, Filters)) ++
            [<<"page=", (integer_to_binary(page_of(Filters)))/binary>>],
    <<"?", (join_bin(~"&", Pairs))/binary>>.

-spec join_bin(binary(), [binary()]) -> binary().
join_bin(_Sep, []) -> ~"";
join_bin(_Sep, [H]) -> H;
join_bin(Sep, [H | T]) -> <<H/binary, Sep/binary, (join_bin(Sep, T))/binary>>.

-spec qs_pair(binary(), binary()) -> [binary()].
qs_pair(_Key, ~"") ->
    [];
qs_pair(Key, Value) ->
    [<<Key/binary, "=", (shigoto_board_html:uri_encode(Value))/binary>>].

-spec bin_field(atom(), map()) -> binary().
bin_field(Key, Filters) ->
    case maps:get(Key, Filters, ~"") of
        V when is_binary(V) -> V;
        _ -> ~""
    end.

ok_list({ok, L}) when is_list(L) -> L;
ok_list(_) -> [].

ok_map({ok, M}) when is_map(M) -> M;
ok_map(_) -> #{}.
