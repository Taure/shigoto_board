-module(shigoto_board_confirm_tests).
-include_lib("eunit/include/eunit.hrl").

-define(M, shigoto_board_confirm).
-define(SCOPE, #{through => 41, count => 7}).

confirm_test_() ->
    {foreach, fun() -> ok end, fun(_) -> application:unset_env(shigoto_board, confirm_secret) end, [
            fun a_confirmation_is_checked_as_issued/0,
            fun a_request_without_one_confirms_nothing/0,
            fun it_runs_out/0,
            fun it_belongs_to_one_browser/0,
            fun it_covers_what_it_was_issued_for/0,
            fun the_secret_is_the_hosts_when_it_is_long_enough/0,
            fun malformed_values_are_refused/0
        ]}.

a_confirmation_is_checked_as_issued() ->
    Qs = ?M:issue(req(~"a"), ?SCOPE),
    ?assertMatch(
        [{~"confirm", <<_:43/binary>>}, {~"through", ~"41"}, {~"count", ~"7"}, {~"expires", _}],
        cow_qs:parse_qs(Qs)
    ),
    ?assertEqual({confirmed, ?SCOPE}, ?M:check(req(~"a"), cow_qs:parse_qs(Qs))),
    [Expires] = [Value || {~"expires", <<Value/binary>>} <- cow_qs:parse_qs(Qs)],
    Left = binary_to_integer(Expires) - erlang:system_time(second),
    ?assert(Left >= 58 andalso Left =< 60).

a_request_without_one_confirms_nothing() ->
    [
        ?assertEqual({Qs, none}, {Qs, ?M:check(req(~"a"), Qs)})
     || Qs <- [[], [{~"through", ~"41"}], [{~"state", ~"discarded"}, {~"page", ~"2"}]]
    ].

it_runs_out() ->
    Now = erlang:system_time(second),
    ?assertEqual(
        {confirmed, ?SCOPE},
        ?M:check(req(~"a"), cow_qs:parse_qs(?M:issue(req(~"a"), ?SCOPE, Now + 5)))
    ),
    [
        ?assertEqual(
            {Expires, refused},
            {Expires, ?M:check(req(~"a"), cow_qs:parse_qs(?M:issue(req(~"a"), ?SCOPE, Expires)))}
        )
     || Expires <- [Now - 1, Now - 3600, 1]
    ].

it_belongs_to_one_browser() ->
    Qs = cow_qs:parse_qs(?M:issue(req(~"a"), ?SCOPE)),
    [
        ?assertEqual({Req, refused}, {Req, ?M:check(Req, Qs)})
     || Req <- [req(~"b"), #{headers => #{}}, #{}, #{headers => #{~"x-csrf-token" => 7}}]
    ].

it_covers_what_it_was_issued_for() ->
    Qs = cow_qs:parse_qs(?M:issue(req(~"a"), ?SCOPE)),
    [
        ?assertEqual(
            {Name, Value, refused},
            {Name, Value, ?M:check(req(~"a"), lists:keystore(Name, 1, Qs, {Name, Value}))}
        )
     || {Name, Value} <- [
            {~"through", ~"42"},
            {~"through", ~"410"},
            {~"count", ~"8"},
            {~"count", ~"70"},
            {~"expires", ~"99999999999"},
            {~"confirm", binary:copy(~"A", 43)}
        ]
    ],
    Swapped = ?M:issue(req(~"a"), #{through => 7, count => 41}),
    ?assertNotEqual(
        proplists:get_value(~"confirm", Qs),
        proplists:get_value(~"confirm", cow_qs:parse_qs(Swapped))
    ).

the_secret_is_the_hosts_when_it_is_long_enough() ->
    Own = cow_qs:parse_qs(?M:issue(req(~"a"), ?SCOPE)),
    ?assertEqual(32, byte_size(shigoto_board:confirm_secret())),
    ?assertEqual(shigoto_board:confirm_secret(), shigoto_board:confirm_secret()),
    Host = binary:copy(~"h", 32),
    application:set_env(shigoto_board, confirm_secret, Host),
    ?assertEqual(Host, shigoto_board:confirm_secret()),
    ?assertEqual(refused, ?M:check(req(~"a"), Own)),
    Hosted = cow_qs:parse_qs(?M:issue(req(~"a"), ?SCOPE)),
    ?assertEqual({confirmed, ?SCOPE}, ?M:check(req(~"a"), Hosted)),
    [
        begin
            application:set_env(shigoto_board, confirm_secret, Short),
            ?assertEqual({Short, refused}, {Short, ?M:check(req(~"a"), Hosted)}),
            ?assertEqual({Short, {confirmed, ?SCOPE}}, {Short, ?M:check(req(~"a"), Own)})
        end
     || Short <- [
            binary:copy(~"h", 31), ~"", "a list that is longer than thirty-two bytes", undefined
        ]
    ].

malformed_values_are_refused() ->
    [_Confirm | Rest] = Qs = cow_qs:parse_qs(?M:issue(req(~"a"), ?SCOPE)),
    [
        ?assertEqual(
            {Name, Value, refused},
            {Name, Value, ?M:check(req(~"a"), lists:keystore(Name, 1, Qs, {Name, Value}))}
        )
     || Name <- [~"through", ~"count", ~"expires"],
        Value <- [
            ~"",
            ~"0",
            ~"-1",
            ~"+41",
            ~"41 ",
            ~"0x29",
            ~"4e1",
            ~"1234567890123456789",
            true
        ]
    ] ++
        [
            ?assertEqual(
                {Value, refused}, {Value, ?M:check(req(~"a"), [{~"confirm", Value} | Rest])}
            )
         || Value <- [true, ~"", ~"short", binary:copy(~"A", 44), <<0:(43 * 8)>>]
        ] ++
        [
            ?assertEqual(
                {Name, refused},
                {Name, ?M:check(req(~"a"), [Pair || {Key, _Value} = Pair <- Qs, Key =/= Name])}
            )
         || Name <- [~"through", ~"count", ~"expires"]
        ].

req(Token) ->
    #{headers => #{~"x-csrf-token" => binary:copy(Token, 43)}}.
