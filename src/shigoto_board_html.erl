-module(shigoto_board_html).
-moduledoc """
Server-rendered HTML for the Shigoto board (iolist builders, Datastar-driven).

The `*_html/N` functions each render the *inner* of the `#page` live region;
`shigoto_board_page_controller` uses them for the first paint and
`shigoto_board_sse` re-emits the same inner every refresh tick, so first paint
and live patches always agree. `page/4` wraps a region in the full shell.

Filters are a plain GET form and pagination is plain links. Only mutations
(pause/resume/retry/cancel/redrive), row-expand and the stream use Datastar
attributes.

The pages that hold action buttons take a `t:shigoto_board_auth:role/0`: a
`viewer` gets them without the buttons and their column. The arity without a
role renders for an `operator`.

## Output safety

Job rows are data an attacker may control (worker and queue names, args, tags,
errors, meta), so these rules hold for everything rendered here:

- Every dynamic value is HTML-escaped where it is written out (`text/1`,
  `esc/1`), whatever its type. That includes carriage returns and line feeds,
  which are written as `&#13;` and `&#10;`: the markup is sent over SSE, where
  either one ends a line.
- A job's `args`, `meta`, tags and error text pass through
  `shigoto_board_redact:job/1` before they are written out.
- A name, state, count or time in a table cell is written out up to 120 bytes
  and then ends in an ellipsis: worker, queue, cron and callback names are row
  text, not known module names.
- What is written out of one job is bounded: 2048 bytes of any one string in
  `args` or `meta`, of any one error and of the tags together, 32768 bytes of
  `args` and of `meta` as a whole. What was cut is marked ` ... [N bytes, cut]`, `N` being the size
  before the cut. At most 256 tags of a job are read, and the rest are counted
  (`and N more`).
- No dynamic value is ever part of a Datastar expression. Datastar evaluates
  `data-on:*`, `data-init` and `data-show` values as JavaScript after the HTML
  parser has undone the escaping, so escaping cannot protect them. Expressions
  are constants that read what they need from plain `data-board-*` attributes
  (`el.dataset`), and URLs placed there have their dynamic segments
  percent-encoded. The one generated expression is the row-expand signal name,
  built from an integer id.

See `csp_headers/0` for the Content-Security-Policy and why it has to keep
`'unsafe-eval'`.
""".

-export([
    page/4,
    csp_headers/0,
    notice_html/1,
    invalid_setting_html/1,
    unread_html/1,
    overview_html/4,
    queues_html/1,
    queues_html/2,
    workers_html/1,
    jobs_html/2,
    jobs_html/3,
    batches_html/1,
    cron_html/1,
    failures_html/1,
    dlq_html/1,
    dlq_html/2,
    uri_encode/1,
    page_size/0,
    states/0
]).

-type notice() ::
    none
    | iodata()
    | {info, iodata()}
    | {confirm, Question :: iodata(), Label :: iodata(), Url :: iodata()}.

-export_type([notice/0]).

-define(PAGE_SIZE, 25).
-define(STATES, [
    ~"available", ~"executing", ~"retryable", ~"completed", ~"discarded", ~"cancelled"
]).
-define(DOCUMENT_BYTES, 32768).
-define(ERROR_BYTES, 2048).
-define(LAST_ERROR_BYTES, 160).
-define(CELL_BYTES, 120).
-define(TIME_BYTES, 40).
-define(EPOCH_SECONDS, 62167219200).

-define(OPEN_STREAM, ~"@get(el.dataset.boardStream, {retry: 'always', retryInterval: 3000})").
-define(POST_ACTION,
    ~"@post(el.dataset.boardAction, {headers: {'x-csrf-token': document.body.dataset.boardCsrf}})"
).
-define(DISMISS, ~"el.closest('.alert').remove()").

-define(NAV, [
    {~"", ~"Overview"},
    {~"queues", ~"Queues"},
    {~"workers", ~"Workers"},
    {~"jobs", ~"Jobs"},
    {~"batches", ~"Batches"},
    {~"cron", ~"Cron"},
    {~"failures", ~"Failures"},
    {~"dlq", ~"Dead-Letter"}
]).

%% ---------------------------------------------------------------------------
%% shell
%% ---------------------------------------------------------------------------

-doc "How many jobs a page of the jobs table and of the dead-letter table holds.".
-spec page_size() -> pos_integer().
page_size() -> ?PAGE_SIZE.

-doc "The states a job can be in, which are the states the jobs page filters by.".
-spec states() -> [binary()].
states() -> ?STATES.

-doc """
Full page shell around a live region. StreamPath opens the SSE stream;
CsrfToken (from `shigoto_board_csrf:token/1`) is what the action buttons send
back in the `x-csrf-token` header.
""".
-spec page(binary(), binary() | none, iodata(), binary()) -> iodata().
page(Active, StreamPath, Inner, CsrfToken) ->
    P = shigoto_board:prefix(),
    [
        ~"<!DOCTYPE html><html lang=\"en\"><head><meta charset=\"utf-8\">",
        ~"<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">",
        ~"<title>Shigoto Board \x{00B7} ",
        page_title(Active),
        ~"</title><link rel=\"stylesheet\" href=\"",
        esc(P),
        ~"/assets/css/shigoto_board.css\">",
        ~"<script type=\"module\" src=\"",
        esc(P),
        ~"/assets/js/datastar.js\"></script></head><body data-board-csrf=\"",
        esc(CsrfToken),
        ~"\">",
        nav(P, Active),
        ~"<main class=\"main\">",
        notice_html(none),
        stage(StreamPath, Inner),
        ~"</main></body></html>"
    ].

-doc """
The notice region, which sits above the live region and outside it, so a
refresh tick does not wipe it. An action patches it with what it could not do
(plain text), with what it did (`{info, Text}`), with a question whose button
posts to `Url` (`{confirm, Question, Label, Url}`), or with `none` to clear it.
""".
-spec notice_html(notice()) -> iodata().
notice_html(none) ->
    ~"<div id=\"notice\"></div>";
notice_html({info, Text}) ->
    [~"<div id=\"notice\"><div class=\"alert alert-blue\">", esc(Text), ~"</div></div>"];
notice_html({confirm, Question, Label, Url}) ->
    [
        ~"<div id=\"notice\"><div class=\"alert alert-blue\">",
        esc(Question),
        ~" ",
        post_button(~"btn-green", esc(Label), Url),
        ~" <button class=\"btn btn-sm\" data-on:click=\"",
        ?DISMISS,
        ~"\">Do nothing</button></div></div>"
    ];
notice_html(Text) ->
    [~"<div id=\"notice\"><div class=\"alert alert-red\">", esc(Text), ~"</div></div>"].

-doc "The live region while Shigoto refuses one of its own settings.".
-spec invalid_setting_html(atom()) -> iodata().
invalid_setting_html(Setting) ->
    [
        ~"<div class=\"alert alert-red\">The Shigoto setting ",
        text(Setting),
        ~" is invalid. Nothing can be read from Shigoto until it is fixed.</div>"
    ].

-doc """
The live region while Shigoto answers an error to what the page reads. `Why`
is `shigoto_board_failure:why/1`.
""".
-spec unread_html(iodata()) -> iodata().
unread_html(Why) ->
    [
        ~"<div class=\"alert alert-red\">This page could not be read from Shigoto: ",
        esc(Why),
        ~". It shows nothing until it can.</div>"
    ].

stage(none, Inner) ->
    [~"<div id=\"page\">", Inner, ~"</div>"];
stage(StreamPath, Inner) ->
    [
        ~"<div data-board-stream=\"",
        esc(StreamPath),
        ~"\" data-init=\"",
        ?OPEN_STREAM,
        ~"\"><div id=\"page\">",
        Inner,
        ~"</div></div>"
    ].

nav(P, Active) ->
    Links = [nav_item(P, Active, Page, Label) || {Page, Label} <- ?NAV],
    [
        ~"<nav class=\"nav\"><span class=\"nav-brand\">Shigoto</span>",
        ~"<div class=\"nav-links\">",
        Links,
        ~"</div></nav>"
    ].

nav_item(P, Active, Page, Label) ->
    Cls =
        case Page =:= Active of
            true -> ~"active";
            false -> ~""
        end,
    [
        ~"<a href=\"",
        esc(P),
        ~"/",
        Page,
        ~"\" class=\"",
        Cls,
        ~"\">",
        Label,
        ~"</a>"
    ].

page_title(~"") -> ~"Overview";
page_title(~"dlq") -> ~"Dead-Letter";
page_title(Page) -> esc(capitalise(Page)).

-doc """
Response headers for a full page.

The policy starts from `default-src 'none'` and allows only what the board
uses, all same-origin: its stylesheet, the self-hosted Datastar bundle, the
stream and action requests, and the filter form.

`script-src` has to keep `'unsafe-eval'`: Datastar compiles every `data-*`
expression with `new Function(...)` and ships no build that avoids it. There is
no `'unsafe-inline'`, so inline `<script>` elements and `on*=` handlers stay
blocked, as are scripts Datastar is told to execute by a response. Because of
`'unsafe-eval'`, markup injection would still be script execution through a
`data-*` attribute, which is why the escaping rules in the moduledoc are the
real defence and the policy only the backstop.

`style-src` is `'self'` only: the markup holds no `style` attribute and no
`<style>` element. `img-src 'self'` is there for the host's favicon; the board
has no images of its own.
""".
-spec csp_headers() -> map().
csp_headers() ->
    #{
        ~"content-type" => ~"text/html; charset=utf-8",
        ~"cache-control" => ~"no-store",
        ~"x-content-type-options" => ~"nosniff",
        ~"x-frame-options" => ~"DENY",
        ~"referrer-policy" => ~"same-origin",
        ~"content-security-policy" =>
            ~"default-src 'none'; script-src 'self' 'unsafe-eval'; style-src 'self'; connect-src 'self'; img-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'"
    }.

%% ---------------------------------------------------------------------------
%% overview
%% ---------------------------------------------------------------------------

overview_html(Counts, Queues, Workers, StaleCount) ->
    [
        refresh_info(),
        stale_alert(StaleCount),
        ~"<div class=\"stat-grid\">",
        stat_card(~"Available", ~"text-blue", maps:get(available, Counts, 0)),
        stat_card(~"Executing", ~"text-amber", maps:get(executing, Counts, 0)),
        stat_card(~"Retryable", ~"text-yellow", maps:get(retryable, Counts, 0)),
        stat_card(~"Completed", ~"text-green", maps:get(completed, Counts, 0)),
        stat_card(~"Discarded", ~"text-red", maps:get(discarded, Counts, 0)),
        stat_card(~"Cancelled", ~"", maps:get(cancelled, Counts, 0)),
        ~"</div>",
        card(
            ~"Queues",
            table(
                [~"Queue", ~"Available", ~"Executing", ~"Retryable"],
                [~"", ~"text-right", ~"text-right", ~"text-right"],
                [overview_queue_row(Q) || Q <- Queues]
            )
        ),
        card(
            ~"Workers",
            table(
                [~"Worker", ~"Total", ~"Executing", ~"Completed", ~"Discarded"],
                [~"", ~"text-right", ~"text-right", ~"text-right", ~"text-right"],
                [overview_worker_row(W) || W <- Workers]
            )
        )
    ].

overview_queue_row(Q) ->
    row([
        {~"", [text(maps:get(queue, Q, ~"")), unknown_state_badge(Q)]},
        {~"text-right", text(maps:get(available, Q, 0))},
        {~"text-right", text(maps:get(executing, Q, 0))},
        {~"text-right", text(maps:get(retryable, Q, 0))}
    ]).

overview_worker_row(W) ->
    row([
        {~"mono", text(maps:get(worker, W, ~"unknown"))},
        {~"text-right", text(maps:get(total, W, 0))},
        {~"text-right", text(maps:get(executing, W, 0))},
        {~"text-right", text(maps:get(completed, W, 0))},
        {~"text-right", text(maps:get(discarded, W, 0))}
    ]).

%% ---------------------------------------------------------------------------
%% queues
%% ---------------------------------------------------------------------------

-spec queues_html([map()]) -> iodata().
queues_html(Queues) ->
    queues_html(Queues, operator).

-spec queues_html([map()], shigoto_board_auth:role()) -> iodata().
queues_html(Queues, Role) ->
    P = shigoto_board:prefix(),
    [
        refresh_info(),
        card(
            ~"Queues",
            table(
                [~"Queue", ~"Status", ~"Available", ~"Executing", ~"Retryable"] ++
                    for_operator(Role, [~"Actions"]),
                [~"", ~"", ~"text-right", ~"text-right", ~"text-right"] ++
                    for_operator(Role, [~""]),
                [queue_row(P, Q, Role) || Q <- Queues]
            )
        )
    ].

-spec for_operator(shigoto_board_auth:role(), [Item]) -> [Item].
for_operator(operator, Items) -> Items;
for_operator(viewer, _Items) -> [].

queue_row(P, Q, Role) ->
    QName = fmt(maps:get(queue, Q, ~"")),
    IsPaused = maps:get(is_paused, Q, false),
    row(
        [
            {~"", [text(QName), unknown_state_badge(Q)]},
            {~"", status_badge(IsPaused)},
            {~"text-right", text(maps:get(available, Q, 0))},
            {~"text-right", text(maps:get(executing, Q, 0))},
            {~"text-right", text(maps:get(retryable, Q, 0))}
        ] ++ for_operator(Role, [{~"", queue_actions(P, QName)}])
    ).

%% Shigoto counts rows whose state is none of its own under `other`. No queue
%% claims such a row, and the state filter cannot select it.
unknown_state_badge(#{other := N}) when is_integer(N), N > 0 ->
    [
        ~" <span class=\"badge badge-yellow\">",
        integer_to_binary(N),
        ~" in an unknown state</span>"
    ];
unknown_state_badge(_Queue) ->
    ~"".

status_badge(true) -> ~"<span class=\"badge badge-yellow\">paused</span>";
status_badge(_) -> ~"<span class=\"badge badge-green\">active</span>".

queue_actions(P, QName) ->
    Queue = [P, ~"/queues/", uri_encode(QName)],
    [
        post_button(~"btn-red", ~"Pause", [Queue, ~"/pause"]),
        ~" ",
        post_button(~"btn-green", ~"Resume", [Queue, ~"/resume"])
    ].

%% ---------------------------------------------------------------------------
%% workers
%% ---------------------------------------------------------------------------

workers_html([]) ->
    [refresh_info(), card(~"Workers", ~"<p class=\"empty\">No worker data available</p>")];
workers_html(Workers) ->
    Title = [~"Workers ", count_badge(~"badge-blue", length(Workers))],
    [
        refresh_info(),
        card(
            Title,
            table(
                [
                    ~"Worker",
                    ~"Total",
                    ~"Available",
                    ~"Executing",
                    ~"Completed",
                    ~"Retryable",
                    ~"Discarded"
                ],
                [
                    ~"",
                    ~"text-right",
                    ~"text-right",
                    ~"text-right",
                    ~"text-right",
                    ~"text-right",
                    ~"text-right"
                ],
                [worker_row(W) || W <- Workers]
            )
        )
    ].

worker_row(W) ->
    row([
        {~"mono", text(maps:get(worker, W, ~"unknown"))},
        {~"text-right", text(maps:get(total, W, 0))},
        {~"text-right", text(maps:get(available, W, 0))},
        {~"text-right", text(maps:get(executing, W, 0))},
        {~"text-right", text(maps:get(completed, W, 0))},
        {~"text-right", text(maps:get(retryable, W, 0))},
        {~"text-right", text(maps:get(discarded, W, 0))}
    ]).

%% ---------------------------------------------------------------------------
%% batches
%% ---------------------------------------------------------------------------

batches_html([]) ->
    [refresh_info(), card(~"Active Batches", ~"<p class=\"empty\">No active batches</p>")];
batches_html(Batches) ->
    [
        refresh_info(),
        card(
            ~"Active Batches",
            table(
                [
                    ~"ID",
                    ~"Callback",
                    ~"State",
                    ~"Progress",
                    ~"Completed",
                    ~"Discarded",
                    ~"Total"
                ],
                [~"", ~"", ~"", ~"", ~"text-right", ~"text-right", ~"text-right"],
                [batch_row(B) || B <- Batches]
            )
        )
    ].

batch_row(B) ->
    Total = count(maps:get(total_jobs, B, 0)),
    Completed = count(maps:get(completed_jobs, B, 0)),
    Discarded = count(maps:get(discarded_jobs, B, 0)),
    Done = Completed + Discarded,
    Pct =
        case Total of
            0 -> 0;
            _ -> (Done * 100) div Total
        end,
    row([
        {~"mono", text(maps:get(id, B, 0))},
        {~"mono", text(fmt_callback(maps:get(callback_worker, B, null)))},
        {~"", [~"<span class=\"badge\">", text(maps:get(state, B, ~"active")), ~"</span>"]},
        {~"", progress_bar(Pct)},
        {~"text-right", text(Completed)},
        {~"text-right", text(Discarded)},
        {~"text-right", text(Total)}
    ]).

%% An element, not a styled width: the policy has no `'unsafe-inline'` for
%% styles, so a `style` attribute would be dropped by the browser.
progress_bar(Pct) ->
    Done = integer_to_binary(percent(Pct)),
    [
        ~"<progress class=\"bar\" max=\"100\" value=\"",
        Done,
        ~"\" aria-label=\"",
        Done,
        ~"% done\">",
        Done,
        ~"%</progress>"
    ].

-spec percent(integer()) -> 0..100.
percent(Pct) when Pct < 0 -> 0;
percent(Pct) when Pct > 100 -> 100;
percent(Pct) -> Pct.

%% ---------------------------------------------------------------------------
%% cron (static page - no live refresh)
%% ---------------------------------------------------------------------------

cron_html([]) ->
    card(~"Cron Entries", ~"<p class=\"empty\">No cron entries configured</p>");
cron_html(Entries) ->
    Title = [~"Cron Entries ", count_badge(~"badge-blue", length(Entries))],
    card(
        Title,
        table(
            [~"Name", ~"Schedule", ~"Worker", ~"Queue"],
            [~"", ~"mono", ~"mono", ~""],
            [cron_row(E) || E <- Entries]
        )
    ).

cron_row({Name, Schedule, Worker, _Args}) ->
    row([
        {~"", text(Name)},
        {~"mono", text(Schedule)},
        {~"mono", text(Worker)},
        {~"", text(worker_queue(Worker))}
    ]);
cron_row({Name, Schedule, Worker, Args, _Opts}) ->
    cron_row({Name, Schedule, Worker, Args});
cron_row(_Entry) ->
    row([{~"", ~"malformed entry"}, {~"mono", ~"-"}, {~"mono", ~"-"}, {~"", ~"-"}]).

worker_queue(Worker) when is_atom(Worker) ->
    try Worker:queue() of
        Q when is_binary(Q) -> Q;
        _ -> ~"default"
    catch
        _:_ -> ~"default"
    end;
worker_queue(_) ->
    ~"default".

%% ---------------------------------------------------------------------------
%% failures (stale jobs)
%% ---------------------------------------------------------------------------

failures_html([]) ->
    [refresh_info(), card(~"Stale Jobs", ~"<p class=\"empty\">No stale jobs detected</p>")];
failures_html(Stale) ->
    N = length(Stale),
    Title = [~"Stale Jobs ", count_badge(~"badge-red", N)],
    [
        refresh_info(),
        ~"<div class=\"alert alert-red\">",
        integer_to_binary(N),
        ~" stale job(s) detected - these may be zombie processes</div>",
        card(
            Title,
            table(
                [~"ID", ~"Worker", ~"Queue", ~"Runs", ~"Last Heartbeat"],
                [~"mono", ~"mono", ~"", ~"text-right", ~"text-red"],
                [stale_row(J) || J <- Stale]
            )
        )
    ].

stale_row(J) ->
    row([
        {~"mono", text(maps:get(id, J, 0))},
        {~"mono", text(maps:get(worker, J, ~"unknown"))},
        {~"", text(maps:get(queue, J, ~"default"))},
        {~"text-right", text(maps:get(attempt, J, 0))},
        {~"text-red", timestamp(maps:get(heartbeat_at, J, null))}
    ]).

%% ---------------------------------------------------------------------------
%% dead-letter (discarded jobs + redrive)
%% ---------------------------------------------------------------------------

-spec dlq_html([map()]) -> iodata().
dlq_html(Jobs) ->
    dlq_html(Jobs, operator).

-spec dlq_html([map()], shigoto_board_auth:role()) -> iodata().
dlq_html([], _Role) ->
    [refresh_info(), card(~"Dead-Letter", ~"<p class=\"empty\">No discarded jobs</p>")];
dlq_html(Jobs, Role) ->
    P = shigoto_board:prefix(),
    N = length(Jobs),
    Title = [
        ~"Dead-Letter ",
        count_badge(~"badge-red", N),
        for_operator(Role, [~" ", redrive_all_button(P)])
    ],
    [
        refresh_info(),
        card(
            Title,
            table(
                [~"ID", ~"Worker", ~"Queue", ~"Runs", ~"Last Error", ~"Discarded"] ++
                    for_operator(Role, [~"Actions"]),
                [~"mono", ~"mono", ~"", ~"text-right", ~"", ~"text-dim"] ++
                    for_operator(Role, [~""]),
                [dlq_row(P, J, Role) || J <- Jobs]
            )
        )
    ].

dlq_row(P, J0, Role) ->
    J = shigoto_board_redact:job(J0),
    IdBin = integer_to_binary(count(maps:get(id, J, 0))),
    row(
        [
            {~"mono", IdBin},
            {~"mono", text(maps:get(worker, J, ~"unknown"))},
            {~"", text(maps:get(queue, J, ~"default"))},
            {~"text-right", text(maps:get(attempt, J, 0))},
            {~"", last_error(maps:get(errors, J, []))},
            {~"text-dim", timestamp(maps:get(discarded_at, J, undefined))}
        ] ++ for_operator(Role, [{~"", redrive_button(P, IdBin)}])
    ).

redrive_button(P, IdBin) ->
    post_button(~"btn-green", ~"Redrive", [P, ~"/dlq/", IdBin, ~"/redrive"]).

redrive_all_button(P) ->
    post_button(~"btn-green", ~"Redrive all", [P, ~"/dlq/redrive-all"]).

last_error(Errors) ->
    case [Entry || Entry <- format_errors(Errors), put_back(Entry) =:= none] of
        [] ->
            ~"-";
        Failures ->
            Msg =
                case lists:last(Failures) of
                    E when is_map(E) ->
                        fmt(maps:get(~"error", E, maps:get(error, E, ~"unknown")));
                    _ ->
                        ~"unknown"
                end,
            [
                ~"<span class=\"mono error-msg\">",
                esc(shigoto_board_text:shortened(Msg, ?LAST_ERROR_BYTES)),
                ~"</span>"
            ]
    end.

%% ---------------------------------------------------------------------------
%% jobs
%% ---------------------------------------------------------------------------

-spec jobs_html([map()], map()) -> iodata().
jobs_html(Jobs, Filters) ->
    jobs_html(Jobs, Filters, operator).

-spec jobs_html([map()], map(), shigoto_board_auth:role()) -> iodata().
jobs_html(Jobs, Filters, Role) ->
    P = shigoto_board:prefix(),
    Page = maps:get(page, Filters, 1),
    HasNext = length(Jobs) =:= ?PAGE_SIZE andalso Page < shigoto_board:max_page(),
    FilterQs = filter_qs(Filters),
    ActionQs = page_qs(FilterQs, Page),
    [
        refresh_info(),
        filter_bar(P, Filters),
        card(
            [~"Jobs ", count_badge(~"badge-blue", [~"Page ", integer_to_binary(Page)])],
            [
                jobs_table(P, Jobs, ActionQs, Role),
                pagination(P, Page, HasNext, FilterQs)
            ]
        )
    ].

filter_bar(P, Filters) ->
    FS = maps:get(filter_state, Filters, ~""),
    FQ = maps:get(filter_queue, Filters, ~""),
    FW = maps:get(filter_worker, Filters, ~""),
    [
        ~"<div class=\"card filter-bar\"><form class=\"filter-row\" method=\"get\" action=\"",
        esc(P),
        ~"/jobs\">",
        filter_group(
            ~"State",
            ~"filter-state",
            [
                ~"<select class=\"filter-select\" id=\"filter-state\" name=\"state\">",
                state_option(FS, ~"", ~"All"),
                [state_option(FS, State, capitalise(State)) || State <- ?STATES],
                ~"</select>"
            ]
        ),
        filter_group(
            ~"Queue",
            ~"filter-queue",
            [
                ~"<input class=\"filter-input\" id=\"filter-queue\" type=\"text\" name=\"queue\" placeholder=\"e.g. default\" value=\"",
                esc(fmt(FQ)),
                ~"\">"
            ]
        ),
        filter_group(
            ~"Worker",
            ~"filter-worker",
            [
                ~"<input class=\"filter-input\" id=\"filter-worker\" type=\"text\" name=\"worker\" placeholder=\"e.g. my_worker\" value=\"",
                esc(fmt(FW)),
                ~"\">"
            ]
        ),
        ~"<div class=\"filter-group\"><span class=\"filter-label\">&nbsp;</span>",
        ~"<button class=\"btn btn-sm\" type=\"submit\">Filter</button></div>",
        ~"</form></div>"
    ].

filter_group(Label, Id, Control) ->
    [
        ~"<div class=\"filter-group\"><label class=\"filter-label\" for=\"",
        Id,
        ~"\">",
        Label,
        ~"</label>",
        Control,
        ~"</div>"
    ].

state_option(Current, Value, Label) ->
    Sel =
        case Current =:= Value of
            true -> ~" selected";
            false -> ~""
        end,
    [~"<option value=\"", Value, ~"\"", Sel, ~">", Label, ~"</option>"].

jobs_table(_P, [], _FilterQs, _Role) ->
    ~"<p class=\"empty\">No jobs match the current filters</p>";
jobs_table(P, Jobs, FilterQs, Role) ->
    Now = erlang:system_time(second),
    [
        ~"<table><thead><tr><th></th><th>ID</th><th>Worker</th><th>Queue</th><th>State</th>",
        ~"<th class=\"text-right\">Runs</th><th>Inserted</th>",
        for_operator(Role, [~"<th>Actions</th>"]),
        ~"</tr></thead><tbody>",
        [job_rows(P, Job, Now, FilterQs, Role) || Job <- Jobs],
        ~"</tbody></table>"
    ].

job_rows(P, Job0, Now, FilterQs, Role) ->
    Job = shigoto_board_redact:job(Job0),
    IdBin = integer_to_binary(count(maps:get(id, Job, 0))),
    Sig = [~"$_open_", IdBin],
    JobState = fmt(maps:get(state, Job, ~"unknown")),
    [
        ~"<tr class=\"job-row\" data-on:click=\"",
        Sig,
        ~" = !",
        Sig,
        ~"\">",
        ~"<td class=\"expand-col\">\x{25B6}</td>",
        td(~"mono", IdBin),
        td(~"mono", text(maps:get(worker, Job, ~"unknown"))),
        td(~"", text(maps:get(queue, Job, ~"default"))),
        td(~"", [~"<span class=\"badge ", state_badge(JobState), ~"\">", text(JobState), ~"</span>"]),
        td(~"text-right", runs(JobState, Job)),
        td(~"text-dim", time_ago(maps:get(inserted_at, Job, undefined), Now)),
        for_operator(Role, [
            ~"<td class=\"actions-cell\">",
            job_actions(P, JobState, IdBin, FilterQs),
            ~"</td>"
        ]),
        ~"</tr>",
        detail_row(Sig, Job, length(for_operator(Role, [actions])) + 7)
    ].

%% Shigoto counts a run each time a node takes a job, and raises `max_attempts`
%% by one each time a run is given back (a snooze, a put-back, a node that
%% stops), so `attempt` over `max_attempts` reads as far more failures than
%% there were. The difference is what holds: the runs the job may still take.
runs(State, Job) ->
    Runs = maps:get(attempt, Job, 0),
    [text(Runs), runs_left(State, Runs, maps:get(max_attempts, Job, undefined))].

runs_left(State, _Runs, _Most) when
    State =:= ~"completed"; State =:= ~"discarded"; State =:= ~"cancelled"
->
    ~"";
runs_left(_State, Runs, Most) when is_integer(Runs), is_integer(Most), Most > Runs ->
    left(Most - Runs);
runs_left(_State, Runs, Most) when is_integer(Runs), is_integer(Most) ->
    left(0);
runs_left(_State, _Runs, _Most) ->
    ~"".

-spec left(integer()) -> iodata().
left(Runs) ->
    [~" <span class=\"text-dim\">(", integer_to_binary(Runs), ~" left)</span>"].

%% The buttons Shigoto has something to do for: it retries a job that was
%% discarded or cancelled, and cancels one that has not finished.
job_actions(P, State, IdBin, FilterQs) when State =:= ~"discarded"; State =:= ~"cancelled" ->
    action_button(~"btn-green", ~"Retry", P, IdBin, ~"retry", FilterQs);
job_actions(P, State, IdBin, FilterQs) when
    State =:= ~"available"; State =:= ~"executing"; State =:= ~"retryable"
->
    action_button(~"btn-red", ~"Cancel", P, IdBin, ~"cancel", FilterQs);
job_actions(_P, _State, _IdBin, _FilterQs) ->
    ~"".

action_button(Cls, Label, P, IdBin, Action, FilterQs) ->
    post_button(Cls, Label, [P, ~"/jobs/", IdBin, ~"/", Action, FilterQs]).

detail_row(Sig, Job, Columns) ->
    Args = shigoto_board_text:cut(fmt_json(maps:get(args, Job, ~"{}")), ?DOCUMENT_BYTES),
    Meta = shigoto_board_text:cut(fmt_json(maps:get(meta, Job, ~"{}")), ?DOCUMENT_BYTES),
    Errors = format_errors(maps:get(errors, Job, [])),
    [
        ~"<tr class=\"detail-row\" data-show=\"",
        Sig,
        ~"\"><td colspan=\"",
        integer_to_binary(Columns),
        ~"\"><div class=\"detail-grid\">",
        detail_section(~"Args", [~"<pre class=\"detail-pre\">", esc(Args), ~"</pre>"]),
        detail_section(~"Timestamps", [
            detail_kv(~"Inserted", timestamp(maps:get(inserted_at, Job, undefined))),
            detail_kv(~"Scheduled", timestamp(maps:get(scheduled_at, Job, undefined))),
            detail_kv(~"Attempted", timestamp(maps:get(attempted_at, Job, undefined))),
            detail_kv(~"Completed", timestamp(maps:get(completed_at, Job, undefined)))
        ]),
        detail_section(~"Meta", [
            detail_kv(~"Progress", [text(maps:get(progress, Job, 0)), ~"%"]),
            detail_kv(~"Tags", [
                esc(shigoto_board_text:cut(fmt_tags(maps:get(tags, Job, [])), ?ERROR_BYTES)),
                more_tags(maps:get(more_tags, Job, 0))
            ]),
            ~"<pre class=\"detail-pre\">",
            esc(Meta),
            ~"</pre>"
        ]),
        errors_section(Errors),
        ~"</div></td></tr>"
    ].

detail_section(Label, Body) ->
    [
        ~"<div class=\"detail-section\"><div class=\"detail-label\">",
        Label,
        ~"</div>",
        Body,
        ~"</div>"
    ].

detail_kv(Key, Value) ->
    [
        ~"<div class=\"detail-kv\"><span class=\"detail-key\">",
        Key,
        ~":</span> <span>",
        Value,
        ~"</span></div>"
    ].

errors_section([]) ->
    ~"";
errors_section(Errors) ->
    PutBacks = length([Entry || Entry <- Errors, put_back(Entry) =/= none]),
    [
        ~"<div class=\"detail-section detail-section-full\"><div class=\"detail-label\">Error History (",
        integer_to_binary(length(Errors) - PutBacks),
        ~")",
        put_back_count(PutBacks),
        ~"</div>",
        [error_entry(E) || E <- Errors],
        ~"</div>"
    ].

put_back_count(0) -> ~"";
put_back_count(1) -> ~", put back 1 time";
put_back_count(N) -> [~", put back ", integer_to_binary(N), ~" times"].

error_entry(ErrMap) when is_map(ErrMap) ->
    Msg = fmt(maps:get(~"error", ErrMap, maps:get(error, ErrMap, ~"unknown"))),
    case put_back(ErrMap) of
        none ->
            Attempt = fmt(maps:get(~"attempt", ErrMap, maps:get(attempt, ErrMap, ~"?"))),
            [
                ~"<div class=\"error-entry\"><span class=\"error-attempt\">Run ",
                text(Attempt),
                ~"</span><pre class=\"detail-pre error-msg\">",
                esc(Msg),
                ~"</pre></div>"
            ];
        PutBack ->
            [
                ~"<div class=\"error-entry\"><span class=\"put-back\">Put back",
                put_back_duration(PutBack),
                ~"</span><pre class=\"detail-pre\">",
                esc(Msg),
                ~"</pre></div>"
            ]
    end;
error_entry(Other) ->
    error_entry(#{error => fmt(Other)}).

%% Shigoto marks the entry of a job it put back, because the node could not
%% run it, with `snoozed` (the seconds). That run was not a failed attempt.
-spec put_back(term()) -> none | {put_back, term()}.
put_back(#{~"snoozed" := Seconds}) -> {put_back, Seconds};
put_back(#{snoozed := Seconds}) -> {put_back, Seconds};
put_back(_Entry) -> none.

put_back_duration({put_back, Seconds}) when is_integer(Seconds), Seconds >= 0 ->
    [~" for ", integer_to_binary(Seconds), ~"s"];
put_back_duration(_PutBack) ->
    ~"".

pagination(P, Page, HasNext, FilterQs) ->
    [
        ~"<div class=\"pagination\">",
        page_link(P, ~"Previous", Page > 1, page_qs(FilterQs, Page - 1)),
        ~"<span class=\"page-info\">Page ",
        integer_to_binary(Page),
        ~"</span>",
        page_link(P, ~"Next", HasNext, page_qs(FilterQs, Page + 1)),
        ~"</div>"
    ].

page_link(_P, Label, false, _Qs) ->
    [~"<button class=\"btn btn-sm\" disabled>", Label, ~"</button>"];
page_link(P, Label, true, Qs) ->
    [~"<a class=\"btn btn-sm\" href=\"", esc(P), ~"/jobs", esc(Qs), ~"\">", Label, ~"</a>"].

%% ---------------------------------------------------------------------------
%% query-string helpers (filters <-> URL)
%% ---------------------------------------------------------------------------

filter_qs(Filters) ->
    Pairs =
        qs_pair(~"state", maps:get(filter_state, Filters, ~"")) ++
            qs_pair(~"queue", maps:get(filter_queue, Filters, ~"")) ++
            qs_pair(~"worker", maps:get(filter_worker, Filters, ~"")),
    case Pairs of
        [] -> ~"";
        _ -> [~"?", lists:join(~"&", Pairs)]
    end.

page_qs(FilterQs, Page) ->
    PageBin = integer_to_binary(Page),
    case iolist_to_binary(FilterQs) of
        <<>> -> [~"?page=", PageBin];
        _ -> [FilterQs, ~"&page=", PageBin]
    end.

qs_pair(_Key, ~"") -> [];
qs_pair(Key, Value) -> [[Key, ~"=", uri_encode(Value)]].

-doc """
Percent-encode every byte that is not an RFC 3986 unreserved character. Works
on bytes, so it never fails on a value that is not valid UTF-8.
""".
-spec uri_encode(binary()) -> binary().
uri_encode(Bin) ->
    <<<<(encode_byte(Byte))/binary>> || <<Byte>> <= Bin>>.

-spec encode_byte(byte()) -> binary().
encode_byte(Byte) when
    Byte >= $a, Byte =< $z;
    Byte >= $A, Byte =< $Z;
    Byte >= $0, Byte =< $9;
    Byte =:= $-;
    Byte =:= $.;
    Byte =:= $_;
    Byte =:= $~
->
    <<Byte>>;
encode_byte(Byte) ->
    <<$%, (hex_digit(Byte bsr 4)), (hex_digit(Byte band 15))>>.

hex_digit(N) when N < 10 -> $0 + N;
hex_digit(N) -> $A + N - 10.

%% ---------------------------------------------------------------------------
%% small shared render helpers
%% ---------------------------------------------------------------------------

refresh_info() ->
    ~"<p class=\"refresh-info\">Auto-refreshes live</p>".

card(Title, Body) ->
    [~"<div class=\"card\"><div class=\"card-title\">", Title, ~"</div>", Body, ~"</div>"].

count_badge(Cls, N) when is_integer(N) ->
    count_badge(Cls, integer_to_binary(N));
count_badge(Cls, Label) ->
    [~"<span class=\"badge ", Cls, ~"\">", Label, ~"</span>"].

stat_card(Label, ColorClass, Value) ->
    [
        ~"<div class=\"stat\"><div class=\"stat-label\">",
        Label,
        ~"</div><div class=\"stat-value ",
        ColorClass,
        ~"\">",
        text(Value),
        ~"</div></div>"
    ].

stale_alert(0) ->
    ~"";
stale_alert(Count) ->
    [
        ~"<div class=\"alert alert-red\">",
        text(Count),
        ~" stale job(s) detected - possible zombie processes</div>"
    ].

table(Headers, Classes, Rows) ->
    [
        ~"<table><thead><tr>",
        [th(C, H) || {C, H} <- lists:zip(Classes, Headers)],
        ~"</tr></thead><tbody>",
        Rows,
        ~"</tbody></table>"
    ].

th(~"", H) -> [~"<th>", H, ~"</th>"];
th(Cls, H) -> [~"<th class=\"", Cls, ~"\">", H, ~"</th>"].

row(Cells) ->
    [~"<tr>", [td(Cls, Body) || {Cls, Body} <- Cells], ~"</tr>"].

td(~"", Body) -> [~"<td>", Body, ~"</td>"];
td(Cls, Body) -> [~"<td class=\"", Cls, ~"\">", Body, ~"</td>"].

%% The action URL is data on the element; the expression that posts it is the
%% same constant for every button.
post_button(Cls, Label, Url) ->
    [
        ~"<button class=\"btn btn-sm ",
        Cls,
        ~"\" data-board-action=\"",
        esc(Url),
        ~"\" data-on:click=\"",
        ?POST_ACTION,
        ~"\">",
        Label,
        ~"</button>"
    ].

%% ---------------------------------------------------------------------------
%% formatting
%% ---------------------------------------------------------------------------

%% A value in a table cell or next to a label.
-spec text(term()) -> binary().
text(Value) ->
    esc(shigoto_board_text:shortened(fmt(Value), ?CELL_BYTES)).

timestamp(Value) ->
    text(fmt_timestamp(Value)).

-spec count(term()) -> integer().
count(N) when is_integer(N) -> N;
count(_) -> 0.

-spec fmt(term()) -> binary().
fmt(N) when is_integer(N) -> integer_to_binary(N);
fmt(V) when is_binary(V) -> V;
fmt(V) when is_atom(V) -> atom_to_binary(V);
fmt(V) -> iolist_to_binary(io_lib:format(~"~p", [V])).

fmt_callback(null) -> ~"-";
fmt_callback(V) when is_binary(V) -> V;
fmt_callback(V) when is_atom(V) -> atom_to_binary(V);
fmt_callback(_) -> ~"-".

state_badge(~"completed") -> ~"badge-green";
state_badge(~"executing") -> ~"badge-blue";
state_badge(~"available") -> ~"badge-blue";
state_badge(~"retryable") -> ~"badge-yellow";
state_badge(~"discarded") -> ~"badge-red";
state_badge(~"cancelled") -> ~"badge-gray";
state_badge(_) -> ~"".

capitalise(<<First, Rest/binary>>) when First >= $a, First =< $z ->
    <<(First - 32), Rest/binary>>;
capitalise(Bin) ->
    Bin.

-spec time_ago(term(), integer()) -> binary().
time_ago(undefined, _Now) ->
    ~"-";
time_ago(null, _Now) ->
    ~"-";
time_ago(Timestamp, Now) ->
    try
        format_duration(Now - system_seconds(Timestamp))
    catch
        _:_ -> ~"-"
    end.

%% A time arrives as a UTC tuple or as text. Text is read as RFC 3339, with
%% the offset it names: `Z`, `+02:00`, the `+00` PostgreSQL prints, or none,
%% which is UTC as a tuple is.
-spec system_seconds(term()) -> integer().
system_seconds({{Y, Mo, D}, {H, Mi, S}}) when
    is_integer(Y), is_integer(Mo), is_integer(D), is_integer(H), is_integer(Mi), is_integer(S)
->
    calendar:datetime_to_gregorian_seconds({{Y, Mo, D}, {H, Mi, S}}) - ?EPOCH_SECONDS;
system_seconds(Text) when is_binary(Text), byte_size(Text) =< ?TIME_BYTES ->
    Time = binary_to_list(Text),
    first_read([Time, Time ++ ":00", Time ++ "Z"]).

-spec first_read([string(), ...]) -> integer().
first_read([Time | Rest]) ->
    try
        calendar:rfc3339_to_system_time(Time, [{unit, second}])
    catch
        error:_ when Rest =/= [] -> first_read(Rest)
    end.

-spec format_duration(integer()) -> binary().
format_duration(S) when S < 0 -> ~"just now";
format_duration(S) when S < 60 -> <<(integer_to_binary(S))/binary, "s ago">>;
format_duration(S) when S < 3600 -> <<(integer_to_binary(S div 60))/binary, "m ago">>;
format_duration(S) when S < 86400 -> <<(integer_to_binary(S div 3600))/binary, "h ago">>;
format_duration(S) -> <<(integer_to_binary(S div 86400))/binary, "d ago">>.

fmt_timestamp(undefined) ->
    ~"-";
fmt_timestamp(null) ->
    ~"-";
fmt_timestamp({{Y, Mo, D}, {H, Mi, S}}) ->
    iolist_to_binary(
        io_lib:format(~"~4..0B-~2..0B-~2..0B ~2..0B:~2..0B:~2..0B UTC", [Y, Mo, D, H, Mi, S])
    );
fmt_timestamp(V) when is_binary(V) ->
    V;
fmt_timestamp(_) ->
    ~"-".

fmt_json(V) when is_binary(V) ->
    try
        Decoded = json:decode(V),
        iolist_to_binary(json:encode(Decoded))
    catch
        _:_ -> V
    end;
fmt_json(V) when is_map(V) ->
    try
        iolist_to_binary(json:encode(V))
    catch
        _:_ -> ~"{}"
    end;
fmt_json(_) ->
    ~"{}".

fmt_tags([]) ->
    ~"none";
fmt_tags(Tags) when is_list(Tags) ->
    shigoto_board_text:joined(~", ", [fmt(T) || T <- Tags]);
fmt_tags(V) when is_binary(V) ->
    try
        case json:decode(V) of
            List when is_list(List) -> fmt_tags(List);
            _ -> V
        end
    catch
        _:_ -> V
    end;
fmt_tags(_) ->
    ~"none".

%% `shigoto_board_redact:job/1` keeps the first tags of a job and counts the
%% rest.
more_tags(More) when is_integer(More), More > 0 ->
    [~" and ", integer_to_binary(More), ~" more"];
more_tags(_None) ->
    ~"".

format_errors(Errors) when is_binary(Errors) ->
    try
        case json:decode(Errors) of
            List when is_list(List) -> List;
            _ -> []
        end
    catch
        _:_ -> []
    end;
format_errors(Errors) when is_list(Errors) ->
    Errors;
format_errors(_) ->
    [].

%% HTML-escape for element bodies and double-quoted attribute values. This is
%% not enough for a Datastar expression: see the moduledoc.
%%
%% CR and LF are written as character references. The browser reads the same
%% text, and the markup of a value never holds a line break of its own, so
%% where an SSE line ends does not depend on what a value contains.
-spec esc(iodata()) -> binary().
esc(Bin) when is_binary(Bin) ->
    escaped(Bin, [
        {~"&", ~"&amp;"},
        {~"<", ~"&lt;"},
        {~">", ~"&gt;"},
        {~"\"", ~"&quot;"},
        {~"'", ~"&#39;"},
        {~"\r", ~"&#13;"},
        {~"\n", ~"&#10;"}
    ]);
esc(IoList) when is_list(IoList) ->
    esc(iolist_to_binary(IoList)).

-spec escaped(binary(), [{binary(), binary()}]) -> binary().
escaped(Bin, []) ->
    Bin;
escaped(Bin, [{Char, Reference} | Rest]) ->
    escaped(binary:replace(Bin, Char, Reference, [global]), Rest).
