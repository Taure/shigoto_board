-module(shigoto_board_asset_tests).
-include_lib("eunit/include/eunit.hrl").

-define(SERVER, shigoto_board_test_server).

asset_test_() ->
    {setup, fun() -> ?SERVER:start([{prefix, ~"/shigoto"}]) end, fun ?SERVER:stop/1, fun(Server) ->
        [
            {"serves the stylesheet", fun() -> serves_stylesheet(Server) end},
            {"serves the datastar bundle", fun() -> serves_script(Server) end},
            [
                {binary_to_list(Path), fun() -> escapes_are_not_found(Server, Path) end}
             || Path <- escape_attempts()
            ]
        ]
    end}.

serves_stylesheet(Server) ->
    Response = ?SERVER:request(Server, ~"GET /shigoto/assets/css/shigoto_board.css HTTP/1.1"),
    ?assertEqual(200, ?SERVER:status(Response)),
    ?assertEqual(~"text/css", ?SERVER:header(~"content-type", Response)),
    ?assertNotEqual(nomatch, binary:match(?SERVER:body(Response), ~".nav")).

serves_script(Server) ->
    Response = ?SERVER:request(Server, ~"GET /shigoto/assets/js/datastar.js HTTP/1.1"),
    ?assertEqual(200, ?SERVER:status(Response)),
    ?assertNotEqual(nomatch, binary:match(?SERVER:body(Response), ~"Datastar")).

escapes_are_not_found(Server, Path) ->
    Response = ?SERVER:request(Server, [~"GET ", Path, ~" HTTP/1.1"]),
    ?assertEqual({Path, 404}, {Path, ?SERVER:status(Response)}),
    ?assertEqual(nomatch, binary:match(?SERVER:body(Response), ~"erl_opts")),
    ?assertEqual(nomatch, binary:match(?SERVER:body(Response), ~"root:")).

escape_attempts() ->
    [
        ~"/shigoto/assets/../../../rebar.config",
        ~"/shigoto/assets/js/../../../../rebar.config",
        ~"/shigoto/assets/css/../../../../../rebar.config",
        ~"/shigoto/assets/./../../../rebar.config",
        ~"/shigoto/assets/%2e%2e/%2e%2e/%2e%2e/rebar.config",
        ~"/shigoto/assets/%2E%2E/%2E%2E/%2E%2E/rebar.config",
        ~"/shigoto/assets/.%2e/.%2e/.%2e/rebar.config",
        ~"/shigoto/assets/..%2f..%2f..%2frebar.config",
        ~"/shigoto/assets/%2e%2e%2f%2e%2e%2f%2e%2e%2frebar.config",
        ~"/shigoto/assets/..%5c..%5c..%5crebar.config",
        ~"/shigoto/assets/..\\..\\..\\rebar.config",
        ~"/shigoto/assets/%252e%252e/%252e%252e/%252e%252e/rebar.config",
        ~"/shigoto/assets/..;/..;/..;/rebar.config",
        ~"/shigoto/assets//etc/passwd",
        ~"/shigoto/assets/%2fetc%2fpasswd",
        ~"/shigoto/assets/js/datastar.js%00.css",
        ~"/shigoto/assets/js/.datastar.js",
        ~"/shigoto/assets/css/unknown.css"
    ].
