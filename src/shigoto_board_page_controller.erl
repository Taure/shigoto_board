-module(shigoto_board_page_controller).
-moduledoc """
Nova controllers for the board pages.

Each page server-renders the full shell (`shigoto_board_html:page/4`) with a
first-paint snapshot and a `data-init` stream path; the stream
(`shigoto_board_sse`) then repaints the live region. `page_inner/3` is the
single place that maps a page to its data + HTML, so the first paint and the
live patches always agree. Cron is a static page (no stream).

A page is rendered for the `t:shigoto_board_auth:role/0` of its request: a
`viewer` gets it without the action buttons.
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
    heartbeat/1,
    page_inner/2,
    page_inner/3,
    page_atom/1,
    filters_from_qs/1,
    filters_from_request/1,
    request_qs/1,
    has_control_character/1
]).

-define(MAX_FILTER_BYTES, 255).

%% ---------------------------------------------------------------------------
%% controllers
%% ---------------------------------------------------------------------------

-doc "GET <prefix>/heartbeat: 200 for whoever the auth hook lets through.".
-spec heartbeat(map()) -> {status, 200}.
heartbeat(_Req) ->
    {status, 200}.

-type page() :: {status, 200, map(), binary(), map()}.

-spec index(map()) -> page().
index(Req) ->
    full(Req, ~"", stream_path(~"overview"), inner_for(Req, overview, undefined)).

-spec queues(map()) -> page().
queues(Req) ->
    full(Req, ~"queues", stream_path(~"queues"), inner_for(Req, queues, undefined)).

-spec workers(map()) -> page().
workers(Req) ->
    full(Req, ~"workers", stream_path(~"workers"), inner_for(Req, workers, undefined)).

-spec batches(map()) -> page().
batches(Req) ->
    full(Req, ~"batches", stream_path(~"batches"), inner_for(Req, batches, undefined)).

-spec failures(map()) -> page().
failures(Req) ->
    full(Req, ~"failures", stream_path(~"failures"), inner_for(Req, failures, undefined)).

-spec dlq(map()) -> page().
dlq(Req) ->
    full(Req, ~"dlq", stream_path(~"dlq"), inner_for(Req, dlq, undefined)).

-spec cron(map()) -> page().
cron(Req) ->
    %% Static page - cron entries are config, not runtime state.
    full(Req, ~"cron", none, inner_for(Req, cron, undefined)).

-spec jobs(map()) -> page() | {status, 400}.
jobs(Req) ->
    case filters_from_request(Req) of
        {ok, Filters} ->
            full(Req, ~"jobs", jobs_stream_path(Filters), inner_for(Req, jobs, Filters));
        {error, _Refused} ->
            {status, 400}
    end.

inner_for(Req, Page, Filters) ->
    page_inner(Page, Filters, shigoto_board_auth:role(Req)).

%% ---------------------------------------------------------------------------
%% shared render dispatch
%% ---------------------------------------------------------------------------

-doc "`page_inner/3` for an `operator`.".
-spec page_inner(atom(), term()) -> iodata().
page_inner(Page, Filters) ->
    page_inner(Page, Filters, operator).

-doc """
Map a page to its freshly-gathered data, rendered to the live region inner for
`Role`.

Shigoto raises `{shigoto_config, {invalid, Setting, Value}}` where it reads a
setting it cannot use. The region then names the setting instead of the page
failing. When Shigoto answers `{error, Reason}` to a read, the region says that
the page could not be read and why, as far as `m:shigoto_board_failure` keeps
it, in place of tables that would look empty.
""".
-spec page_inner(atom(), term(), shigoto_board_auth:role()) -> iodata().
page_inner(Page, Filters, Role) ->
    try
        inner(Page, Filters, Role)
    catch
        error:{shigoto_config, {invalid, Setting, _Value}} when is_atom(Setting) ->
            shigoto_board_html:invalid_setting_html(Setting);
        throw:{shigoto_board_unread, Failure} ->
            shigoto_board_html:unread_html(shigoto_board_failure:why(Failure))
    end.

-spec inner(atom(), term(), shigoto_board_auth:role()) -> iodata().
inner(overview, _, _) ->
    Counts = ok_map(shigoto_dashboard:job_counts()),
    Queues = ok_list(shigoto_dashboard:queue_stats()),
    Workers = ok_list(shigoto_dashboard:worker_stats()),
    Stale = ok_list(shigoto_dashboard:stale_jobs()),
    shigoto_board_html:overview_html(Counts, Queues, Workers, length(Stale));
inner(queues, _, Role) ->
    shigoto_board_html:queues_html(ok_list(shigoto_dashboard:queue_stats()), Role);
inner(workers, _, _) ->
    shigoto_board_html:workers_html(ok_list(shigoto_dashboard:worker_stats()));
inner(batches, _, _) ->
    shigoto_board_html:batches_html(ok_list(shigoto_dashboard:batch_stats()));
inner(failures, _, _) ->
    shigoto_board_html:failures_html(ok_list(shigoto_dashboard:stale_jobs()));
inner(dlq, _, Role) ->
    Discarded = ok_list(
        shigoto_dashboard:search_jobs(#{
            state => ~"discarded", limit => shigoto_board_html:page_size()
        })
    ),
    shigoto_board_html:dlq_html(Discarded, Role);
inner(cron, _, _) ->
    shigoto_board_html:cron_html(shigoto_config:cron_entries());
inner(jobs, Filters, Role) when is_map(Filters) ->
    Jobs = ok_list(shigoto_dashboard:search_jobs(search_map(Filters))),
    shigoto_board_html:jobs_html(Jobs, Filters, Role).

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
So is a `page` beyond `shigoto_board:max_page/0` or longer than 18 bytes. A
shorter `page` that is not a number, or is below 1, is page 1.
""".
-spec filters_from_qs([{binary(), binary() | true}]) ->
    {ok, map()} | {error, control_character | page_out_of_range}.
filters_from_qs(Qs) ->
    case {[Pair || Pair <- Qs, has_control_character(Pair)], qs_page(Qs)} of
        {[], {ok, Page}} ->
            {ok, #{
                filter_state => state_filter(qs_val(~"state", Qs)),
                filter_queue => text_filter(qs_val(~"queue", Qs)),
                filter_worker => text_filter(qs_val(~"worker", Qs)),
                page => Page
            }};
        {[], error} ->
            {error, page_out_of_range};
        _ ->
            {error, control_character}
    end.

-doc "`filters_from_qs/1` of the query string of `Req`.".
-spec filters_from_request(map()) ->
    {ok, map()} | {error, control_character | page_out_of_range | malformed_query_string}.
filters_from_request(Req) ->
    case request_qs(Req) of
        {ok, Qs} -> filters_from_qs(Qs);
        error -> {error, malformed_query_string}
    end.

-doc """
The parsed query string of `Req`, or `error` when it cannot be parsed, as with
a `%` that is not followed by two hex digits.
""".
-spec request_qs(map()) -> {ok, [{binary(), binary() | true}]} | error.
request_qs(Req) ->
    try cowboy_req:parse_qs(Req) of
        Qs -> {ok, Qs}
    catch
        exit:{request_error, qs, _Reason} -> error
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
    case lists:member(State, shigoto_board_html:states()) of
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
    PageSize = shigoto_board_html:page_size(),
    Base = #{limit => PageSize, offset => (Page - 1) * PageSize},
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

-spec qs_page([{binary(), binary() | true}]) -> {ok, pos_integer()} | error.
qs_page(Qs) ->
    case proplists:get_value(~"page", Qs) of
        V when is_binary(V), byte_size(V) > 18 ->
            error;
        V when is_binary(V) ->
            try binary_to_integer(V) of
                Page when Page > 0 ->
                    case Page =< shigoto_board:max_page() of
                        true -> {ok, Page};
                        false -> error
                    end;
                _ ->
                    {ok, 1}
            catch
                _:_ -> {ok, 1}
            end;
        _ ->
            {ok, 1}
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
    <<"?", (shigoto_board_text:joined(~"&", Pairs))/binary>>.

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

-spec ok_list(term()) -> list().
ok_list(Answer) ->
    case shigoto_board_failure:read(Answer) of
        {ok, L} when is_list(L) -> L;
        Other -> unread(Other)
    end.

-spec ok_map(term()) -> map().
ok_map(Answer) ->
    case shigoto_board_failure:read(Answer) of
        {ok, M} when is_map(M) -> M;
        Other -> unread(Other)
    end.

%% Caught by `page_inner/3`: one read that failed is the whole region unread.
-spec unread({ok, term()} | {failed, shigoto_board_failure:failure()}) -> no_return().
unread({failed, Failure}) -> throw({shigoto_board_unread, Failure});
unread({ok, _NotThatShape}) -> throw({shigoto_board_unread, unknown}).
