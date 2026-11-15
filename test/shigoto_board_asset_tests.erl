-module(shigoto_board_asset_tests).
-include_lib("eunit/include/eunit.hrl").

-define(SERVER, shigoto_board_test_server).

asset_test_() ->
    {setup, fun() -> ?SERVER:start([{prefix, ~"/shigoto"}, {auth, none}]) end, fun ?SERVER:stop/1,
        fun(Server) ->
            [
                {"serves the stylesheet", fun() -> serves_stylesheet(Server) end},
                {"serves the datastar bundle", fun() -> serves_script(Server) end},
                {"only GET is routed", fun() -> only_get(Server) end},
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
    ?assertEqual(~"nosniff", ?SERVER:header(~"x-content-type-options", Response)),
    ?assertNotEqual(nomatch, binary:match(?SERVER:body(Response), ~".nav")).

serves_script(Server) ->
    Response = ?SERVER:request(Server, ~"GET /shigoto/assets/js/datastar.js HTTP/1.1"),
    ?assertEqual(200, ?SERVER:status(Response)),
    ?assertEqual(~"text/javascript", ?SERVER:header(~"content-type", Response)),
    ?assertEqual(~"nosniff", ?SERVER:header(~"x-content-type-options", Response)),
    ?assertNotEqual(nomatch, binary:match(?SERVER:body(Response), ~"Datastar")).

only_get(Server) ->
    Response = ?SERVER:request(Server, ~"POST /shigoto/assets/js/datastar.js HTTP/1.1", [
        {~"content-length", ~"0"}
    ]),
    ?assertEqual(405, ?SERVER:status(Response)).

assets_resolve_inside_priv_test() ->
    _ = application:load(shigoto_board),
    Dir = code:priv_dir(shigoto_board),
    ?assert(is_list(Dir)),
    PrivDir = filename:absname(lists:flatten(io_lib:format(~"~ts", [Dir]))),
    [
        begin
            {sendfile, 200, _Headers, {0, Size, Path}, _ContentType} = Asset,
            ?assert(Size > 0),
            ?assertNotEqual(nomatch, string:prefix(filename:absname(Path), PrivDir)),
            ?assertEqual(nomatch, string:find(Path, ".."))
        end
     || Asset <- [
            shigoto_board_asset_controller:stylesheet(#{}),
            shigoto_board_asset_controller:script(#{})
        ]
    ].

%% The script is someone else's work under its own licence, which travels
%% with it: the notice names the version the script itself names.
the_bundled_script_has_its_licence_beside_it_test() ->
    _ = application:load(shigoto_board),
    {ok, <<"// Datastar ", Script/binary>>} = file:read_file(script_file("datastar.js")),
    [Version, _Code] = binary:split(Script, ~"\n"),
    ?assertEqual(~"v1.0.0", Version),
    {ok, Notice} = file:read_file(script_file("datastar.js.LICENSE")),
    [
        ?assertNotEqual({Text, nomatch}, {Text, binary:match(Notice, Text)})
     || Text <- [
            <<"Datastar ", Version/binary>>,
            ~"MIT License",
            ~"Copyright © Star Federation",
            ~"Permission is hereby granted, free of charge",
            ~"THE SOFTWARE IS PROVIDED \"AS IS\""
        ]
    ].

script_file(Name) ->
    case code:priv_dir(shigoto_board) of
        Priv when is_list(Priv) -> filename:join([Priv, "static/assets/js", Name])
    end.

escapes_are_not_found(Server, Path) ->
    Response = ?SERVER:request(Server, [~"GET ", Path, ~" HTTP/1.1"]),
    ?assertEqual({Path, 404}, {Path, ?SERVER:status(Response)}),
    ?assertEqual(nomatch, binary:match(?SERVER:body(Response), ~"erl_opts")),
    ?assertEqual(nomatch, binary:match(?SERVER:body(Response), ~"root:")).

escape_attempts() ->
    [
        ~"/shigoto/assets/js/datastar.js.LICENSE",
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
        ~"/shigoto/assets/js/datastar.js/..",
        ~"/shigoto/assets/js/.datastar.js",
        ~"/shigoto/assets/js",
        ~"/shigoto/assets/js/",
        ~"/shigoto/assets/",
        ~"/shigoto/assets",
        ~"/shigoto/assets/css/unknown.css"
    ].
