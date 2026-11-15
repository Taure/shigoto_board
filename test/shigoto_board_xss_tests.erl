-module(shigoto_board_xss_tests).
-moduledoc """
Renders every page with hostile values in every field a job row, a queue name
or a cron entry can carry, then checks the markup structurally: only the tags
and attributes the board itself writes may exist, and Datastar expressions must
be the board's own constants.
""".
-include_lib("eunit/include/eunit.hrl").

-define(HTML, shigoto_board_html).
-define(POST_ACTION,
    ~"@post(el.dataset.boardAction, {headers: {'x-csrf-token': document.body.dataset.boardCsrf}})"
).
-define(DISMISS, ~"el.closest('.alert').remove()").

-define(TAGS, [
    ~"!DOCTYPE",
    ~"html",
    ~"head",
    ~"meta",
    ~"title",
    ~"link",
    ~"script",
    ~"body",
    ~"nav",
    ~"main",
    ~"div",
    ~"span",
    ~"p",
    ~"a",
    ~"table",
    ~"thead",
    ~"tbody",
    ~"tr",
    ~"th",
    ~"td",
    ~"button",
    ~"form",
    ~"label",
    ~"select",
    ~"option",
    ~"input",
    ~"pre",
    ~"progress"
]).

-define(ATTRIBUTES, [
    ~"html",
    ~"lang",
    ~"charset",
    ~"name",
    ~"content",
    ~"rel",
    ~"href",
    ~"type",
    ~"src",
    ~"class",
    ~"id",
    ~"colspan",
    ~"max",
    ~"method",
    ~"action",
    ~"value",
    ~"placeholder",
    ~"selected",
    ~"disabled",
    ~"data-board-stream",
    ~"data-board-action",
    ~"data-board-csrf",
    ~"data-init",
    ~"data-show",
    ~"data-on:click"
]).

payloads() ->
    [
        ~"<script>alert(1)</script>",
        ~"\"><img src=x onerror=alert(1)>",
        ~"'><svg onload=alert(1)>",
        ~"');alert(1);//",
        ~"&#39;);alert(1);//",
        ~"&quot; data-on:load=&quot;alert(1)",
        ~"\" data-on:load=\"alert(1)",
        ~"' data-init='alert(1)",
        ~"x\" autofocus onfocus=\"alert(1)",
        ~"${alert(1)}",
        ~"`+alert(1)+`",
        ~"</td></tr></table><script>alert(1)</script>",
        ~"</pre><script>alert(1)</script>",
        ~"javascript:alert(1)",
        ~"../../dlq/redrive-all?",
        ~"a/b?c=d#e",
        ~"\\');alert(1);//",
        <<"q", 0, "\r\n<script>alert(1)</script>">>,
        <<255, 254, "<script>alert(1)</script>">>
    ].

structure_test_() ->
    {setup, fun() -> application:set_env(shigoto_board, prefix, ~"/shigoto") end,
        fun(_) -> application:unset_env(shigoto_board, prefix) end, [
            {Name, fun() -> check(Render(Payload)) end}
         || Payload <- payloads(), {Name, Render} <- renderers()
        ]}.

renderers() ->
    [
        {"overview", fun(X) ->
            ?HTML:overview_html(counts(X), [queue(X)], [worker(X)], 3)
        end},
        {"queues", fun(X) -> ?HTML:queues_html([queue(X)]) end},
        {"queues, read-only", fun(X) -> ?HTML:queues_html([queue(X)], viewer) end},
        {"workers", fun(X) -> ?HTML:workers_html([worker(X)]) end},
        {"jobs", fun(X) -> ?HTML:jobs_html(jobs(X), filters(X)) end},
        {"jobs, read-only", fun(X) -> ?HTML:jobs_html(jobs(X), filters(X), viewer) end},
        {"batches", fun(X) -> ?HTML:batches_html([batch(X)]) end},
        {"cron", fun(X) -> ?HTML:cron_html([{X, X, X, X}, {X, X, lists, #{}}, X]) end},
        {"failures", fun(X) -> ?HTML:failures_html([job(X, ~"executing")]) end},
        {"dlq", fun(X) -> ?HTML:dlq_html([job(X, ~"discarded")]) end},
        {"dlq, read-only", fun(X) -> ?HTML:dlq_html([job(X, ~"discarded")], viewer) end},
        {"notice", fun(X) -> ?HTML:notice_html([~"Could not pause queue ", X, ~"."]) end},
        {"unread page", fun(X) -> ?HTML:unread_html([~"Shigoto answered ", X]) end},
        {"notice of what was done", fun(X) -> ?HTML:notice_html({info, [~"Redrove ", X]}) end},
        {"question", fun(X) ->
            ?HTML:notice_html(
                {confirm, [~"Redrive ", X, ~"?"], X, [
                    ~"/shigoto/dlq/redrive-all?confirm=", ?HTML:uri_encode(X), ~"&through=7"
                ]}
            )
        end},
        {"page shell", fun(X) ->
            ?HTML:page(~"jobs", ~"/shigoto/sse/jobs?page=1", ?HTML:queues_html([queue(X)]), X)
        end},
        {"jobs page from a hostile query string", fun(X) ->
            jobs_page([{~"state", X}, {~"queue", X}, {~"worker", X}, {~"page", X}])
        end}
    ].

jobs_page(Qs) ->
    meck:new(shigoto_dashboard, [non_strict]),
    meck:expect(shigoto_dashboard, search_jobs, 1, {ok, []}),
    try
        case shigoto_board_page_controller:jobs(#{qs => cow_qs:qs(Qs)}) of
            {status, 200, _Headers, Body, _Req} -> Body;
            {status, 400} -> ~""
        end
    after
        meck:unload(shigoto_dashboard)
    end.

counts(X) ->
    #{
        available => X,
        executing => X,
        retryable => 1,
        completed => X,
        discarded => X,
        cancelled => X
    }.

queue(X) ->
    #{queue => X, available => X, executing => X, retryable => X, other => X, is_paused => X}.

worker(X) ->
    #{
        worker => X,
        total => X,
        available => X,
        executing => X,
        completed => X,
        retryable => X,
        discarded => X
    }.

batch(X) ->
    #{
        id => X,
        callback_worker => X,
        state => X,
        total_jobs => X,
        completed_jobs => X,
        discarded_jobs => X
    }.

jobs(X) ->
    [job(X, State) || State <- [~"available", ~"executing", ~"retryable", ~"discarded", X]] ++
        [(job(X, ~"retryable"))#{id => X, args => #{X => X}, meta => #{X => [X]}, tags => X}].

job(X, State) ->
    #{
        id => 7,
        worker => X,
        queue => X,
        state => State,
        attempt => X,
        max_attempts => X,
        progress => X,
        inserted_at => X,
        scheduled_at => X,
        attempted_at => X,
        completed_at => X,
        discarded_at => X,
        heartbeat_at => X,
        args => json(#{~"note" => printable(X)}),
        meta => json(#{
            printable(X) => printable(X),
            ~"_shigoto_deps" => [printable(X)],
            ~"_shigoto_carrier" => #{printable(X) => printable(X)}
        }),
        tags => [X, X],
        errors => [
            #{~"attempt" => X, ~"error" => X},
            #{attempt => 2, error => X},
            #{~"attempt" => X, ~"error" => X, ~"snoozed" => X},
            #{~"attempt" => 3, ~"error" => X, ~"snoozed" => 30},
            X
        ]
    }.

filters(X) ->
    #{filter_state => X, filter_queue => X, filter_worker => X, page => 2}.

json(Term) ->
    iolist_to_binary(json:encode(Term)).

printable(X) ->
    case unicode:characters_to_binary(X) of
        X -> X;
        _ -> ~"<script>alert(1)</script>"
    end.

%% ---------------------------------------------------------------------------
%% structural check
%% ---------------------------------------------------------------------------

check(IoData) ->
    Html = iolist_to_binary(IoData),
    Tags = tags(Html),
    ?assertEqual(count(Html, ~"<"), length(Tags)),
    ?assertEqual(count(Html, ~">"), length(Tags)),
    [check_tag(Tag) || Tag <- Tags],
    ok.

check_tag({closing, Name}) ->
    ?assert(lists:member(Name, ?TAGS));
check_tag({opening, Name, Attributes}) ->
    ?assertEqual({Name, true}, {Name, lists:member(Name, ?TAGS)}),
    [check_attribute(Name, Attribute) || Attribute <- Attributes].

check_attribute(Tag, {Name, Value}) ->
    ?assertEqual({Name, true}, {Name, lists:member(Name, ?ATTRIBUTES)}),
    check_value(Tag, Name, Value).

check_value(_Tag, ~"data-init", Value) ->
    ?assertEqual(~"@get(el.dataset.boardStream, {retry: 'always', retryInterval: 3000})", Value);
check_value(~"button", ~"data-on:click", Value) ->
    ?assertEqual({Value, true}, {Value, lists:member(Value, [?POST_ACTION, ?DISMISS])});
check_value(~"tr", ~"data-on:click", Value) ->
    ?assertEqual(match, re:run(Value, ~"^\\$_open_[0-9]+ = !\\$_open_[0-9]+$", [{capture, none}]));
check_value(_Tag, ~"data-show", Value) ->
    ?assertEqual(match, re:run(Value, ~"^\\$_open_[0-9]+$", [{capture, none}]));
check_value(_Tag, Name, Value) when
    Name =:= ~"data-board-action"; Name =:= ~"data-board-stream"; Name =:= ~"href"; Name =:= ~"src"
->
    Url = unescape(Value),
    ?assertEqual(
        {Url, match},
        {Url,
            re:run(Url, ~"^/shigoto(/[A-Za-z0-9._~%-]*)*(\\?[A-Za-z0-9._~%=&-]*)?$", [
                {capture, none}
            ])}
    );
check_value(~"progress", Name, Value) when Name =:= ~"value"; Name =:= ~"max" ->
    ?assertEqual(match, re:run(Value, ~"^(100|[0-9]{1,2})$", [{capture, none}]));
check_value(_Tag, _Name, _Value) ->
    ok.

tags(Html) ->
    Pattern =
        ~"<(/?)([A-Za-z!][A-Za-z0-9]*)((?:\\s+[^\\s=<>\"']+(?:=\"[^\"<>]*\")?)*)\\s*>",
    case re:run(Html, Pattern, [global, {capture, all_but_first, binary}]) of
        {match, Matches} -> [tag(Match) || Match <- Matches];
        nomatch -> []
    end.

tag([~"/", Name, _Attributes]) ->
    {closing, Name};
tag([~"", Name, Attributes]) ->
    {opening, Name, attributes(Attributes)}.

attributes(Raw) ->
    case
        re:run(Raw, ~"\\s+([^\\s=<>\"']+)(?:=\"([^\"<>]*)\")?", [
            global, {capture, all_but_first, binary}
        ])
    of
        {match, Matches} -> [attribute(Match) || Match <- Matches];
        nomatch -> []
    end.

attribute([Name]) -> {Name, ~""};
attribute([Name, Value]) -> {Name, Value}.

unescape(Value) ->
    unescape(Value, [
        {~"&lt;", ~"<"}, {~"&gt;", ~">"}, {~"&quot;", ~"\""}, {~"&#39;", ~"'"}, {~"&amp;", ~"&"}
    ]).

unescape(Value, []) ->
    Value;
unescape(Value, [{Entity, Char} | Rest]) ->
    unescape(binary:replace(Value, Entity, Char, [global]), Rest).

count(Html, Needle) ->
    length(binary:matches(Html, Needle)).

%% ---------------------------------------------------------------------------
%% the specific defects
%% ---------------------------------------------------------------------------

tags_are_escaped_test() ->
    Job = (job(~"w", ~"retryable"))#{tags => [~"<script>alert(1)</script>", ~"ok"]},
    Html = iolist_to_binary(?HTML:jobs_html([Job], filters(~""))),
    ?assertEqual(nomatch, binary:match(Html, ~"<script>")),
    ?assertNotEqual(nomatch, binary:match(Html, ~"&lt;script&gt;alert(1)&lt;/script&gt;, ok")).

json_tags_are_escaped_test() ->
    Job = (job(~"w", ~"retryable"))#{tags => ~"[\"<img src=x onerror=alert(1)>\"]"},
    Html = iolist_to_binary(?HTML:jobs_html([Job], filters(~""))),
    ?assertEqual(nomatch, binary:match(Html, ~"<img")),
    ?assertNotEqual(nomatch, binary:match(Html, ~"&lt;img src=x onerror=alert(1)&gt;")).

queue_name_never_reaches_an_expression_test() ->
    application:set_env(shigoto_board, prefix, ~"/shigoto"),
    Queue = ~"x');alert(document.domain);//",
    Html = iolist_to_binary(?HTML:queues_html([queue(Queue)])),
    application:unset_env(shigoto_board, prefix),
    ?assertEqual(nomatch, binary:match(Html, ~"@post('")),
    ?assertNotEqual(
        nomatch,
        binary:match(
            Html,
            ~"data-board-action=\"/shigoto/queues/x%27%29%3Balert%28document.domain%29%3B%2F%2F/pause\""
        )
    ),
    ?assertEqual(2, count(Html, <<"data-on:click=\"", ?POST_ACTION/binary, "\"">>)).

error_text_and_args_are_escaped_test() ->
    Evil = ~"<script>alert(1)</script>",
    Job = (job(~"w", ~"discarded"))#{
        args => json(#{~"k" => Evil}), errors => [#{~"attempt" => 1, ~"error" => Evil}]
    },
    Jobs = iolist_to_binary(?HTML:jobs_html([Job], filters(~""))),
    Dlq = iolist_to_binary(?HTML:dlq_html([Job])),
    [?assertEqual(nomatch, binary:match(Html, ~"<script>")) || Html <- [Jobs, Dlq]],
    ?assertEqual(2, count(Jobs, ~"&lt;script&gt;")),
    ?assertEqual(1, count(Dlq, ~"&lt;script&gt;")).

non_integer_id_is_not_rendered_into_an_expression_test() ->
    Job = (job(~"w", ~"retryable"))#{id => ~"1;alert(1)"},
    Html = iolist_to_binary(?HTML:jobs_html([Job], filters(~""))),
    ?assertEqual(nomatch, binary:match(Html, ~"alert(1)")),
    ?assertNotEqual(nomatch, binary:match(Html, ~"$_open_0 = !$_open_0")).

uri_encode_is_total_test() ->
    ?assertEqual(~"a-b_c.d~e", ?HTML:uri_encode(~"a-b_c.d~e")),
    ?assertEqual(~"a%2Fb%20c%3F%27%22%3C%3E%25", ?HTML:uri_encode(~"a/b c?'\"<>%")),
    ?assertEqual(~"%FF%FE%00", ?HTML:uri_encode(<<255, 254, 0>>)),
    ?assertEqual(~"%C3%A5", ?HTML:uri_encode(~"å")).

nothing_is_styled_inline_test() ->
    #{~"content-security-policy" := Policy} = ?HTML:csp_headers(),
    ?assertNotEqual(nomatch, binary:match(Policy, ~"style-src 'self';")),
    Batches = [
        #{id => Id, total_jobs => 8, completed_jobs => Done, discarded_jobs => 1}
     || {Id, Done} <- [{1, 0}, {2, 3}, {3, 7}, {4, 700}]
    ],
    Html = iolist_to_binary(?HTML:batches_html(Batches)),
    ?assertEqual(nomatch, binary:match(Html, ~"style")),
    {match, Values} = re:run(
        Html, ~"<progress class=\"bar\" max=\"100\" value=\"([0-9]+)\"></progress>", [
            global, {capture, [1], binary}
        ]
    ),
    ?assertEqual([[~"12"], [~"50"], [~"100"], [~"100"]], Values).

policy_test() ->
    #{~"content-security-policy" := Policy} = Headers = ?HTML:csp_headers(),
    ?assertNotEqual(nomatch, binary:match(Policy, ~"default-src 'none'")),
    ?assertNotEqual(nomatch, binary:match(Policy, ~"script-src 'self' 'unsafe-eval';")),
    ?assertEqual(nomatch, binary:match(Policy, ~"unsafe-inline")),
    ?assertEqual(nomatch, binary:match(Policy, ~"data:")),
    ?assertEqual(nomatch, binary:match(Policy, ~"*")),
    ?assertNotEqual(nomatch, binary:match(Policy, ~"frame-ancestors 'none'")),
    ?assertNotEqual(nomatch, binary:match(Policy, ~"base-uri 'none'")),
    ?assertNotEqual(nomatch, binary:match(Policy, ~"form-action 'self'")),
    ?assertEqual(~"nosniff", maps:get(~"x-content-type-options", Headers)).
