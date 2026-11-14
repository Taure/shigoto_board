-module(shigoto_board_http_tests).
-include_lib("eunit/include/eunit.hrl").

-define(SERVER, shigoto_board_test_server).

http_test_() ->
    {setup, fun() -> ?SERVER:start([{prefix, ~"/shigoto"}, {auth, none}, {refresh_ms, 50}]) end,
        fun ?SERVER:stop/1, fun(Server) ->
            [
                {"pages render under the prefix", fun() -> pages_render(Server) end},
                {"the stream sends datastar patches", fun() -> stream_patches(Server) end},
                {"unknown paths are not found", fun() -> unknown_is_not_found(Server) end}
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
    ?assertNotEqual(nomatch, binary:match(Bytes, ~"datastar-patch-elements")),
    ?assertNotEqual(nomatch, binary:match(Bytes, ~"selector #page")).

unknown_is_not_found(Server) ->
    ?assertEqual(404, ?SERVER:status(?SERVER:request(Server, get_request(~"/shigoto/nope")))),
    ?assertEqual(404, ?SERVER:status(?SERVER:request(Server, get_request(~"/")))).

get_request(Path) ->
    [~"GET ", Path, ~" HTTP/1.1"].
