-module(shigoto_board_html_tests).
-include_lib("eunit/include/eunit.hrl").

%% ---------------------------------------------------------------------------
%% sample data (shapes mirror shigoto_dashboard returns)
%% ---------------------------------------------------------------------------

counts() ->
    #{
        available => 42,
        executing => 5,
        retryable => 2,
        completed => 1000,
        discarded => 3,
        cancelled => 1
    }.

queues() ->
    [#{queue => ~"default", available => 42, executing => 5, retryable => 2}].

workers() ->
    [
        #{
            worker => ~"my_worker",
            total => 100,
            available => 1,
            executing => 2,
            completed => 90,
            retryable => 1,
            discarded => 6
        }
    ].

jobs() ->
    [
        #{
            id => 7,
            worker => ~"my_worker",
            queue => ~"default",
            state => ~"retryable",
            attempt => 2,
            max_attempts => 3,
            inserted_at => {{2026, 7, 4}, {10, 0, 0}},
            args => ~"{\"x\":1}",
            meta => ~"{}",
            errors => [#{~"attempt" => 1, ~"error" => ~"boom"}]
        }
    ].

batches() ->
    [
        #{
            id => 1,
            callback_worker => my_cb,
            state => ~"active",
            total_jobs => 10,
            completed_jobs => 4,
            discarded_jobs => 1
        }
    ].

discarded() ->
    [
        #{
            id => 11,
            worker => ~"my_worker",
            queue => ~"default",
            attempt => 3,
            max_attempts => 3,
            discarded_at => {{2026, 7, 4}, {8, 0, 0}},
            errors => [#{~"attempt" => 3, ~"error" => ~"kaboom"}]
        }
    ].

stale() ->
    [
        #{
            id => 9,
            worker => ~"w",
            queue => ~"default",
            attempt => 3,
            heartbeat_at => {{2026, 7, 4}, {9, 0, 0}}
        }
    ].

filters() ->
    #{filter_state => ~"retryable", filter_queue => ~"", filter_worker => ~"", page => 1}.

render(IoData) ->
    iolist_to_binary(IoData).

has(Bin, Needle) ->
    binary:match(Bin, Needle) =/= nomatch.

%% ---------------------------------------------------------------------------
%% tests
%% ---------------------------------------------------------------------------

overview_renders_stats_and_tables_test() ->
    B = render(shigoto_board_html:overview_html(counts(), queues(), workers(), 1)),
    ?assert(has(B, ~"stat-value")),
    ?assert(has(B, ~"1000")),
    ?assert(has(B, ~"my_worker")),
    ?assert(has(B, ~"stale job(s)")).

overview_no_stale_hides_alert_test() ->
    B = render(shigoto_board_html:overview_html(counts(), queues(), workers(), 0)),
    ?assertNot(has(B, ~"stale job(s)")).

queues_render_action_buttons_test() ->
    B = render(shigoto_board_html:queues_html(queues())),
    ?assert(has(B, ~"/queues/default/pause")),
    ?assert(has(B, ~"/queues/default/resume")),
    ?assert(has(B, ~"data-on:click")).

jobs_in_an_unknown_state_are_counted_per_queue_test() ->
    Badge = ~"<span class=\"badge badge-yellow\">3 in an unknown state</span>",
    Odd = [#{queue => ~"default", available => 1, other => 3}],
    ?assert(has(render(shigoto_board_html:queues_html(Odd)), Badge)),
    ?assert(has(render(shigoto_board_html:overview_html(counts(), Odd, workers(), 0)), Badge)),
    [
        ?assertNot(has(render(shigoto_board_html:queues_html([Queue])), ~"unknown state"))
     || Queue <- queues() ++ [#{queue => ~"q", other => Other} || Other <- [0, -1, ~"3", null]]
    ].

workers_empty_state_test() ->
    B = render(shigoto_board_html:workers_html([])),
    ?assert(has(B, ~"No worker data available")).

jobs_render_filter_and_actions_test() ->
    B = render(shigoto_board_html:jobs_html(jobs(), filters())),
    ?assert(has(B, ~"filter-bar")),
    ?assert(has(B, ~"<form")),
    ?assertNot(has(B, ~"/jobs/7/retry")),
    ?assert(has(B, ~"/jobs/7/cancel")),
    %% retryable state pre-selected in the filter dropdown
    ?assert(has(B, ~"value=\"retryable\" selected")),
    %% row-expand uses a client-only signal, detail row is present
    ?assert(has(B, ~"$_open_7")),
    ?assert(has(B, ~"detail-row")).

jobs_empty_state_test() ->
    B = render(shigoto_board_html:jobs_html([], filters())),
    ?assert(has(B, ~"No jobs match the current filters")).

batches_render_progress_test() ->
    B = render(shigoto_board_html:batches_html(batches())),
    %% (4 + 1) / 10 = 50%
    ?assert(has(B, ~"<progress class=\"bar\" max=\"100\" value=\"50\"></progress>")),
    ?assert(has(B, ~"my_cb")).

cron_render_test() ->
    B = render(shigoto_board_html:cron_html([{~"nightly", ~"0 0 * * *", some_worker, []}])),
    ?assert(has(B, ~"nightly")),
    ?assert(has(B, ~"some_worker")).

cron_entry_with_options_test() ->
    Entry = {~"nightly", ~"0 0 * * *", some_worker, #{~"api_key" => ~"s3cr3t"}, #{
        timezone => ~"Europe/Stockholm"
    }},
    B = render(shigoto_board_html:cron_html([Entry, {~"bad", ~"* * * * *", #{~"k" => ~"s3cr3t"}}])),
    ?assert(has(B, ~"<td>nightly</td><td class=\"mono\">0 0 * * *</td>")),
    ?assert(has(B, ~"some_worker")),
    ?assert(has(B, ~"malformed entry")),
    ?assertNot(has(B, ~"s3cr3t")),
    ?assertNot(has(B, ~"Stockholm")).

cron_empty_test() ->
    B = render(shigoto_board_html:cron_html([])),
    ?assert(has(B, ~"No cron entries configured")).

failures_render_test() ->
    B = render(shigoto_board_html:failures_html(stale())),
    ?assert(has(B, ~"Stale Jobs")),
    ?assert(has(B, ~"2026-07-04 09:00:00")).

dlq_render_rows_and_redrive_test() ->
    B = render(shigoto_board_html:dlq_html(discarded())),
    ?assert(has(B, ~"Dead-Letter")),
    ?assert(has(B, ~"/dlq/11/redrive")),
    ?assert(has(B, ~"/dlq/redrive-all")),
    ?assert(has(B, ~"data-on:click")),
    ?assert(has(B, ~"kaboom")),
    ?assert(has(B, ~"2026-07-04 08:00:00")).

the_last_page_has_no_next_test() ->
    Jobs = [#{id => Id, state => ~"available"} || Id <- lists:seq(1, 25)],
    Filters = fun(Page) ->
        #{filter_state => ~"", filter_queue => ~"", filter_worker => ~"", page => Page}
    end,
    Before = render(shigoto_board_html:jobs_html(Jobs, Filters(399))),
    ?assert(has(Before, ~"/jobs?page=400\">Next</a>")),
    Last = render(shigoto_board_html:jobs_html(Jobs, Filters(400))),
    ?assert(has(Last, ~"<button class=\"btn btn-sm\" disabled>Next</button>")),
    ?assert(has(Last, ~"/jobs?page=399\">Previous</a>")),
    ?assertNot(has(Last, ~"page=401")).

a_long_name_is_shortened_test_() ->
    Long = <<(binary:copy(~"w", 119))/binary, "\x{00E5}"/utf8, (binary:copy(~"x", 5000))/binary>>,
    Shown = <<(binary:copy(~"w", 119))/binary, "\x{2026}"/utf8>>,
    Filters = #{filter_state => ~"", filter_queue => ~"", filter_worker => ~"", page => 1},
    Job = #{
        id => 7,
        worker => Long,
        queue => Long,
        state => Long,
        inserted_at => Long,
        errors => [#{~"attempt" => Long, ~"error" => ~"e"}]
    },
    Pages = [
        {"overview",
            fun() ->
                shigoto_board_html:overview_html(
                    #{}, [#{queue => Long}], [#{worker => Long, total => Long}], 0
                )
            end,
            3},
        {"queues", fun() -> shigoto_board_html:queues_html([#{queue => Long}], viewer) end, 1},
        {"workers", fun() -> shigoto_board_html:workers_html([#{worker => Long}]) end, 1},
        {"jobs", fun() -> shigoto_board_html:jobs_html([Job], Filters, viewer) end, 5},
        {"batches",
            fun() ->
                shigoto_board_html:batches_html([#{id => 1, callback_worker => Long, state => Long}])
            end,
            2},
        {"cron", fun() -> shigoto_board_html:cron_html([{Long, Long, Long, #{}}]) end, 3},
        {"failures",
            fun() ->
                shigoto_board_html:failures_html([Job#{heartbeat_at => Long}])
            end,
            3},
        {"dead-letter",
            fun() -> shigoto_board_html:dlq_html([Job#{discarded_at => Long}], viewer) end, 3}
    ],
    [
        {Name, fun() ->
            B = render(Render()),
            ?assertEqual(Times, length(binary:matches(B, Shown))),
            ?assertNot(has(B, ~"xxx")),
            ?assertNot(has(B, <<"w\x{00E5}"/utf8>>))
        end}
     || {Name, Render, Times} <- Pages
    ] ++
        [
            {"a filter keeps its whole value", fun() ->
                Kept = binary:copy(~"q", 255),
                B = render(
                    shigoto_board_html:jobs_html([], Filters#{filter_queue := Kept}, viewer)
                ),
                ?assert(has(B, <<"value=\"", Kept/binary, "\"">>))
            end},
            {"a queue is still acted on by its whole name", fun() ->
                Name = binary:copy(~"q", 300),
                B = render(shigoto_board_html:queues_html([#{queue => Name}], operator)),
                ?assert(has(B, <<"/queues/", Name/binary, "/pause\"">>)),
                ?assert(has(B, <<"<td>", (binary:copy(~"q", 120))/binary, "\x{2026}"/utf8>>))
            end}
        ].

the_buttons_are_the_ones_shigoto_acts_on_test_() ->
    Filters = #{filter_state => ~"", filter_queue => ~"", filter_worker => ~"", page => 1},
    [
        {binary_to_list(State), fun() ->
            B = render(shigoto_board_html:jobs_html([#{id => 7, state => State}], Filters)),
            ?assertEqual({retry, Retry}, {retry, has(B, ~"/jobs/7/retry")}),
            ?assertEqual({retry, Retry}, {retry, has(B, ~">Retry</button>")}),
            ?assertEqual({cancel, Cancel}, {cancel, has(B, ~"/jobs/7/cancel")}),
            ?assertEqual({cancel, Cancel}, {cancel, has(B, ~">Cancel</button>")})
        end}
     || {State, Retry, Cancel} <- [
            {~"available", false, true},
            {~"executing", false, true},
            {~"retryable", false, true},
            {~"discarded", true, false},
            {~"cancelled", true, false},
            {~"completed", false, false},
            {~"something_else", false, false}
        ]
    ].

a_viewer_gets_no_buttons_test_() ->
    Filters = #{filter_state => ~"", filter_queue => ~"", filter_worker => ~"", page => 1},
    [
        {Name, fun() ->
            Operator = render(Render(operator)),
            Viewer = render(Render(viewer)),
            [
                begin
                    ?assert(has(Operator, Needle)),
                    ?assertNot(has(Viewer, Needle))
                end
             || Needle <- [
                    ~"data-board-action",
                    ~"@post",
                    ~"Actions</th>",
                    ~"<button class=\"btn btn-sm btn-"
                ]
            ],
            ?assertEqual(Columns, length(binary:matches(Viewer, ~"<th")) - 1),
            ?assertEqual(Columns + 1, length(binary:matches(Operator, ~"<th")) - 1),
            ?assert(has(Viewer, Shown))
        end}
     || {Name, Render, Columns, Shown} <- [
            {"queues", fun(Role) -> shigoto_board_html:queues_html(queues(), Role) end, 5,
                ~"<td>default</td>"},
            {"jobs", fun(Role) -> shigoto_board_html:jobs_html(jobs(), Filters, Role) end, 7,
                ~"my_worker"},
            {"dead-letter", fun(Role) -> shigoto_board_html:dlq_html(discarded(), Role) end, 6,
                ~"kaboom"}
        ]
    ].

the_detail_row_spans_the_columns_there_are_test() ->
    Filters = #{filter_state => ~"", filter_queue => ~"", filter_worker => ~"", page => 1},
    ?assert(has(render(shigoto_board_html:jobs_html(jobs(), Filters, operator)), ~"colspan=\"8\"")),
    ?assert(has(render(shigoto_board_html:jobs_html(jobs(), Filters, viewer)), ~"colspan=\"7\"")),
    ?assertEqual(
        render(shigoto_board_html:jobs_html(jobs(), Filters)),
        render(shigoto_board_html:jobs_html(jobs(), Filters, operator))
    ),
    ?assertEqual(
        render(shigoto_board_html:queues_html(queues())),
        render(shigoto_board_html:queues_html(queues(), operator))
    ),
    ?assertEqual(
        render(shigoto_board_html:dlq_html(discarded())),
        render(shigoto_board_html:dlq_html(discarded(), operator))
    ).

notices_test() ->
    ?assertEqual(~"<div id=\"notice\"></div>", render(shigoto_board_html:notice_html(none))),
    ?assertEqual(
        ~"<div id=\"notice\"><div class=\"alert alert-red\">a &lt; b</div></div>",
        render(shigoto_board_html:notice_html([~"a ", ~"< b"]))
    ),
    ?assertEqual(
        ~"<div id=\"notice\"><div class=\"alert alert-blue\">a &lt; b</div></div>",
        render(shigoto_board_html:notice_html({info, ~"a < b"}))
    ),
    Question = render(
        shigoto_board_html:notice_html(
            {confirm, ~"Redrive 3 <jobs>?", ~"Redrive <3>", ~"/shigoto/dlq/redrive-all?a=1&b=2"}
        )
    ),
    ?assert(has(Question, ~"<div class=\"alert alert-blue\">Redrive 3 &lt;jobs&gt;? <button")),
    ?assert(has(Question, ~"data-board-action=\"/shigoto/dlq/redrive-all?a=1&amp;b=2\"")),
    ?assert(has(Question, ~">Redrive &lt;3&gt;</button>")),
    ?assert(has(Question, ~"data-on:click=\"el.closest('.alert').remove()\">Do nothing</button>")).

dlq_empty_state_test() ->
    B = render(shigoto_board_html:dlq_html([])),
    ?assert(has(B, ~"No discarded jobs")),
    ?assertNot(has(B, ~"redrive-all")).

dlq_truncates_long_error_test() ->
    Long = binary:copy(~"x", 200),
    Job = #{
        id => 11,
        worker => ~"my_worker",
        queue => ~"default",
        attempt => 3,
        max_attempts => 3,
        discarded_at => {{2026, 7, 4}, {8, 0, 0}},
        errors => [#{~"attempt" => 3, ~"error" => Long}]
    },
    B = render(shigoto_board_html:dlq_html([Job])),
    ?assert(has(B, ~"\x{2026}")),
    ?assertNot(has(B, binary:copy(~"x", 200))).

runs_are_shown_with_what_is_left_test_() ->
    Left = fun(N) ->
        <<" <span class=\"text-dim\">(", (integer_to_binary(N))/binary, " left)</span></td>">>
    end,
    Jobs = fun(Job) ->
        render(shigoto_board_html:jobs_html([Job#{id => 7}], filters()))
    end,
    [
        {"a job given back twenty times", fun() ->
            B = Jobs(#{state => ~"available", attempt => 21, max_attempts => 23}),
            ?assert(has(B, <<">21", (Left(2))/binary>>)),
            ?assertNot(has(B, ~"21/23")),
            ?assert(has(B, ~">Runs</th>")),
            ?assertNot(has(B, ~"Attempt</th>"))
        end},
        {"a running job", fun() ->
            B = Jobs(#{state => ~"executing", attempt => 1, max_attempts => 3}),
            ?assert(has(B, <<">1", (Left(2))/binary>>))
        end},
        {"more runs than the maximum", fun() ->
            B = Jobs(#{state => ~"retryable", attempt => 4, max_attempts => 3}),
            ?assert(has(B, <<">4", (Left(0))/binary>>))
        end},
        {"counters that are not numbers", fun() ->
            B = Jobs(#{state => ~"available", attempt => ~"two", max_attempts => null}),
            ?assert(has(B, ~">two</td>")),
            ?assertNot(has(B, ~" left)"))
        end}
    ] ++
        [
            {binary_to_list(State), fun() ->
                B = Jobs(#{state => State, attempt => 2, max_attempts => 5}),
                ?assert(has(B, ~"<td class=\"text-right\">2</td>")),
                ?assertNot(has(B, ~" left)"))
            end}
         || State <- [~"completed", ~"discarded", ~"cancelled"]
        ] ++
        [
            {"dead-letter", fun() ->
                [Job] = discarded(),
                B = render(
                    shigoto_board_html:dlq_html([Job#{attempt => 9, max_attempts => 9}])
                ),
                ?assert(has(B, ~">Runs</th>")),
                ?assert(has(B, ~"<td class=\"text-right\">9</td>")),
                ?assertNot(has(B, ~"9/9")),
                ?assertNot(has(B, ~"Attempt</th>"))
            end},
            {"failures", fun() ->
                B = render(shigoto_board_html:failures_html([#{id => 1, attempt => 2}])),
                ?assert(has(B, ~">Runs</th>")),
                ?assertNot(has(B, ~"Attempt</th>"))
            end},
            {"an error names its run", fun() ->
                B = Jobs(#{state => ~"retryable", errors => put_back_entries()}),
                ?assert(has(B, ~"class=\"error-attempt\">Run 1</span>")),
                ?assertNot(has(B, ~">Attempt 1<"))
            end}
        ].

%% How long ago a job was inserted, whatever form the time arrives in: a UTC
%% tuple, or text with `Z`, an offset, the offset PostgreSQL prints, or none.
how_long_ago_test_() ->
    [
        {
            iolist_to_binary([Form, ~", ", integer_to_binary(Seconds), ~" s"]),
            {timeout, 30, fun() ->
                ?assertEqual({Shown, true}, same_second(Seconds, Form, Shown))
            end}
        }
     || {Seconds, Shown} <- [
            {0, ~"0s ago"},
            {1, ~"1s ago"},
            {59, ~"59s ago"},
            {60, ~"1m ago"},
            {3599, ~"59m ago"},
            {3600, ~"1h ago"},
            {86399, ~"23h ago"},
            {86400, ~"1d ago"},
            {172800, ~"2d ago"},
            {-3600, ~"just now"}
        ],
        Form <- [~"tuple", ~"Z", ~"+02:00", ~"-05:00", ~"+00", ~"fraction", ~"no offset"]
    ].

%% The page is rendered in the second the time was taken in.
same_second(Seconds, Form, Shown) ->
    Now = erlang:system_time(second),
    B = render(
        shigoto_board_html:jobs_html(
            [#{id => 7, inserted_at => a_time(Now - Seconds, Form)}], filters()
        )
    ),
    case erlang:system_time(second) of
        Now -> {Shown, has(B, <<">", Shown/binary, "<">>)};
        _Later -> same_second(Seconds, Form, Shown)
    end.

a_time(At, ~"tuple") ->
    calendar:system_time_to_universal_time(At, second);
a_time(At, ~"+00") ->
    with_end(At, ~"+00");
a_time(At, ~"fraction") ->
    with_end(At, ~".123456+00");
a_time(At, ~"no offset") ->
    with_end(At, ~"");
a_time(At, Offset) ->
    iolist_to_binary(
        calendar:system_time_to_rfc3339(At, [{unit, second}, {offset, binary_to_list(Offset)}])
    ).

with_end(At, End) ->
    <<Date:10/binary, _T, Time:8/binary, "Z">> = a_time(At, ~"Z"),
    <<Date/binary, " ", Time/binary, End/binary>>.

a_time_that_cannot_be_read_is_a_dash_test_() ->
    [
        {Name, fun() ->
            B = render(
                shigoto_board_html:jobs_html([#{id => 7, inserted_at => Inserted}], filters())
            ),
            ?assert(has(B, ~"<td class=\"text-dim\">-</td>")),
            ?assertNot(has(B, ~" ago")),
            ?assertNot(has(B, ~"just now"))
        end}
     || {Name, Inserted} <- [
            {"a word", ~"soon"},
            {"a number", 42},
            {"half a time", ~"2026-07-04 10"},
            {"a time and more", ~"2026-07-04 10:00:00Z and more"},
            {"a long text", binary:copy(~"2026-07-04 10:00:00Z", 100000)},
            {"none", null}
        ]
    ].

put_back_entries() ->
    [
        #{~"attempt" => 1, ~"error" => ~"error:boom", ~"at" => ~"2026-07-04T10:00:00Z"},
        #{
            ~"attempt" => 2,
            ~"error" => ~"{unknown_worker,<<\"gone_worker\">>}",
            ~"snoozed" => 30
        },
        #{~"attempt" => 3, ~"error" => ~"{gate_failed,rate_limit,noproc}", ~"snoozed" => 5}
    ].

put_back_is_not_a_failed_attempt_test() ->
    [Job] = jobs(),
    B = render(shigoto_board_html:jobs_html([Job#{errors => put_back_entries()}], filters())),
    ?assert(has(B, ~"Error History (1), put back 2 times")),
    ?assert(has(B, ~"Put back for 30s")),
    ?assert(has(B, ~"Put back for 5s")),
    ?assert(has(B, ~"gone_worker")),
    ?assertEqual(1, length(binary:matches(B, ~"class=\"error-attempt\""))),
    ?assertEqual(1, length(binary:matches(B, ~"error-msg"))),
    ?assertEqual(2, length(binary:matches(B, ~"class=\"put-back\""))).

only_put_backs_is_no_error_history_test() ->
    [Job] = jobs(),
    [_Failure | PutBacks] = put_back_entries(),
    B = render(shigoto_board_html:jobs_html([Job#{errors => PutBacks}], filters())),
    ?assert(has(B, ~"Error History (0), put back 2 times")),
    ?assertNot(has(B, ~"error-msg")).

put_back_without_a_duration_test() ->
    [Job] = jobs(),
    Errors = [#{~"attempt" => 1, ~"error" => ~"why", ~"snoozed" => ~"<b>soon</b>"}],
    B = render(shigoto_board_html:jobs_html([Job#{errors => Errors}], filters())),
    ?assert(has(B, ~"Error History (0), put back 1 time<")),
    ?assert(has(B, ~">Put back<")),
    ?assertNot(has(B, ~"soon")).

dlq_last_error_is_the_last_failure_test() ->
    [Job] = discarded(),
    [Failure | PutBacks] = put_back_entries(),
    B = render(shigoto_board_html:dlq_html([Job#{errors => [Failure | PutBacks]}])),
    ?assert(has(B, ~"error:boom")),
    ?assertNot(has(B, ~"gate_failed")),
    Only = render(shigoto_board_html:dlq_html([Job#{errors => PutBacks}])),
    ?assertNot(has(Only, ~"error-msg")).

put_back_survives_hidden_error_text_test() ->
    application:set_env(shigoto_board, redact, all),
    [Job] = jobs(),
    try
        B = render(shigoto_board_html:jobs_html([Job#{errors => put_back_entries()}], filters())),
        ?assert(has(B, ~"Error History (1), put back 2 times")),
        ?assert(has(B, ~"Put back for 30s")),
        ?assertNot(has(B, ~"gone_worker"))
    after
        application:unset_env(shigoto_board, redact)
    end.

page_shell_wraps_region_test() ->
    B = render(shigoto_board_html:page(~"queues", ~"/shigoto/sse/queues", ~"<p>x</p>", ~"tok")),
    ?assert(has(B, ~"<!DOCTYPE html>")),
    ?assert(has(B, ~"datastar.js")),
    ?assert(has(B, ~"data-board-stream=\"/shigoto/sse/queues\"")),
    ?assert(
        has(
            B,
            ~"data-init=\"@get(el.dataset.boardStream, {retry: 'always', retryInterval: 3000})\""
        )
    ),
    ?assert(has(B, ~"id=\"page\"")),
    ?assert(has(B, ~"<main class=\"main\"><div id=\"notice\"></div>")),
    ?assert(has(B, ~"<body data-board-csrf=\"tok\">")),
    %% active nav item marked
    ?assert(has(B, ~"class=\"active\"")).

notice_region_test() ->
    ?assertEqual(~"<div id=\"notice\"></div>", render(shigoto_board_html:notice_html(none))),
    ?assertEqual(
        ~"<div id=\"notice\"><div class=\"alert alert-red\">a &lt;b&gt; &amp; c</div></div>",
        render(shigoto_board_html:notice_html([~"a ", [~"<b>"], ~" & c"]))
    ).

static_page_has_no_stream_test() ->
    B = render(shigoto_board_html:page(~"cron", none, ~"<p>x</p>", ~"tok")),
    ?assertNot(has(B, ~"data-init")).

html_is_escaped_test() ->
    Evil = [
        #{
            worker => ~"<script>",
            total => 0,
            available => 0,
            executing => 0,
            completed => 0,
            retryable => 0,
            discarded => 0
        }
    ],
    B = render(shigoto_board_html:workers_html(Evil)),
    ?assert(has(B, ~"&lt;script&gt;")),
    ?assertNot(has(B, ~"<script>")).
