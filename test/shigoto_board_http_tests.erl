-module(shigoto_board_http_tests).
-include_lib("eunit/include/eunit.hrl").

-define(SERVER, shigoto_board_test_server).

http_test_() ->
    {setup, fun() -> ?SERVER:start([{prefix, ~"/shigoto"}, {auth, none}, {refresh_ms, 50}]) end,
        fun ?SERVER:stop/1, fun(Server) ->
            [
                {"pages render under the prefix", fun() -> pages_render(Server) end},
                {"the stream sends datastar patches", fun() -> stream_patches(Server) end},
                {"unknown paths are not found", fun() -> unknown_is_not_found(Server) end},
                {"a failing action is a notice, not a 500", fun() -> failing_action(Server) end}
            ]
        end}.

pages_render(Server) ->
    [
        ?assertEqual(
            {Path, 200}, {Path, ?SERVER:status(?SERVER:request(Server, get_request(Path)))}
        )
     || Path <- [
            ~"/shigoto/",
            ~"/shigoto/queues",
            ~"/shigoto/workers",
            ~"/shigoto/jobs",
            ~"/shigoto/batches",
            ~"/shigoto/cron",
            ~"/shigoto/failures",
            ~"/shigoto/dlq"
        ]
    ],
    Response = ?SERVER:request(Server, get_request(~"/shigoto/queues")),
    ?assertMatch(<<"text/html", _/binary>>, ?SERVER:header(~"content-type", Response)),
    ?assertNotEqual(undefined, ?SERVER:header(~"content-security-policy", Response)),
    ?assertNotEqual(nomatch, binary:match(?SERVER:body(Response), ~"/shigoto/sse/queues")).

stream_patches(Server) ->
    Socket = ?SERVER:open(Server, [
        get_request(~"/shigoto/sse/queues"), ~"\r\nhost: board.test\r\n\r\n"
    ]),
    {open, Bytes} = ?SERVER:read(Socket, 500),
    ok = gen_tcp:close(Socket),
    ?assertMatch(<<"HTTP/1.1 200", _/binary>>, Bytes),
    ?assertNotEqual(nomatch, binary:match(Bytes, ~"text/event-stream")),
    ?assertNotEqual(nomatch, binary:match(Bytes, ~"\r\ncache-control: no-store\r\n")),
    ?assertEqual(nomatch, binary:match(Bytes, ~"no-cache")),
    ?assertNotEqual(nomatch, binary:match(Bytes, ~"datastar-patch-elements")),
    ?assertNotEqual(nomatch, binary:match(Bytes, ~"selector #page")).

unknown_is_not_found(Server) ->
    ?assertEqual(404, ?SERVER:status(?SERVER:request(Server, get_request(~"/shigoto/nope")))),
    ?assertEqual(404, ?SERVER:status(?SERVER:request(Server, get_request(~"/")))).

failing_action(Server) ->
    Token = binary:copy(~"t", 43),
    Headers = [
        {~"cookie", <<"shigoto_board_csrf=", Token/binary>>},
        {~"x-csrf-token", Token},
        {~"sec-fetch-site", ~"same-origin"},
        {~"content-length", ~"0"}
    ],
    Page = ?SERVER:body(?SERVER:request(Server, get_request(~"/shigoto/jobs"))),
    ?assertNotEqual(nomatch, binary:match(Page, ~"<div id=\"notice\"></div>")),
    stunt:expect(shigoto, retry, fun(_Pool, _Id) -> error({shigoto_db, checkout_timeout}) end),
    stunt:expect(shigoto, cancel, 2, {error, {pgsql_error, #{code => ~"57014", message => ~"m"}}}),
    Retried = ?SERVER:request(Server, ~"POST /shigoto/jobs/7/retry HTTP/1.1", Headers),
    Cancelled = ?SERVER:request(Server, ~"POST /shigoto/jobs/7/cancel HTTP/1.1", Headers),
    stunt:expect(shigoto, retry, 2, ok),
    stunt:expect(shigoto, cancel, 2, ok),
    ?assertEqual(200, ?SERVER:status(Retried)),
    ?assertEqual(200, ?SERVER:status(Cancelled)),
    [
        ?assertEqual(~"no-store", ?SERVER:header(~"cache-control", Answer))
     || Answer <- [Retried, Cancelled, ?SERVER:request(Server, get_request(~"/shigoto/jobs"))]
    ],
    ?assertNotEqual(
        nomatch,
        binary:match(
            ?SERVER:body(Retried), ~"Could not retry job 7: Shigoto answered checkout_timeout."
        )
    ),
    ?assertNotEqual(
        nomatch,
        binary:match(
            ?SERVER:body(Cancelled),
            ~"Could not cancel job 7: the database refused it (SQLSTATE 57014)."
        )
    ),
    ?assertNotEqual(nomatch, binary:match(?SERVER:body(Retried), ~"selector #page")).

get_request(Path) ->
    [~"GET ", Path, ~" HTTP/1.1"].
