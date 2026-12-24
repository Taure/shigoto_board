-module(shigoto_board_confirm_tests).
-include_lib("eunit/include/eunit.hrl").

-define(M, shigoto_board_confirm).
-define(JOBS, ~"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa").
-define(SCOPE, #{from => 30, through => 41, count => 7, jobs => ?JOBS}).

confirm_test_() ->
    {foreach, fun ?M:new_table/0,
        fun(_) ->
            _ = [ets:delete(?M) || ets:whereis(?M) =/= undefined],
            application:unset_env(shigoto_board, confirm_secret)
        end,
        [
            fun a_confirmation_is_checked_as_issued/0,
            fun a_request_without_one_confirms_nothing/0,
            fun it_runs_out/0,
            fun it_belongs_to_one_browser/0,
            fun it_belongs_to_the_client_the_hook_named/0,
            fun it_covers_what_it_was_issued_for/0,
            fun it_is_good_once/0,
            fun what_has_run_out_is_forgotten/0,
            fun nothing_is_confirmed_without_the_table/0,
            fun jobs_are_told_apart_by_id_and_runs/0,
            fun the_secret_is_the_hosts_when_it_is_long_enough/0,
            fun malformed_values_are_refused/0
        ]}.

a_confirmation_is_checked_as_issued() ->
    Qs = ?M:issue(req(~"a"), ?SCOPE),
    ?assertMatch(
        [
            {~"confirm", <<_:43/binary>>},
            {~"nonce", <<_:12/binary>>},
            {~"from", ~"30"},
            {~"through", ~"41"},
            {~"count", ~"7"},
            {~"jobs", ?JOBS},
            {~"expires", _}
        ],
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

it_belongs_to_the_client_the_hook_named() ->
    As = fun(Client) -> (req(~"a"))#{auth_data => #{shigoto_board_client => Client}} end,
    Qs = cow_qs:parse_qs(?M:issue(As(~"ada"), ?SCOPE)),
    [
        ?assertEqual({Req, refused}, {Req, ?M:check(Req, Qs)})
     || Req <- [As(~"bob"), As(ada), As(~"Ada"), req(~"a")]
    ],
    ?assertEqual({confirmed, ?SCOPE}, ?M:check((As(~"ada"))#{peer => {{10, 0, 0, 9}, 4711}}, Qs)),
    Unnamed = cow_qs:parse_qs(?M:issue((req(~"a"))#{peer => {{10, 0, 0, 1}, 80}}, ?SCOPE)),
    ?assertEqual(refused, ?M:check(As(~"ada"), Unnamed)),
    ?assertEqual({confirmed, ?SCOPE}, ?M:check((req(~"a"))#{peer => {{10, 0, 0, 2}, 80}}, Unnamed)).

it_is_good_once() ->
    Qs = cow_qs:parse_qs(?M:issue(req(~"a"), ?SCOPE)),
    ?assertEqual({confirmed, ?SCOPE}, ?M:check(req(~"a"), Qs)),
    ?assertEqual(spent, ?M:check(req(~"a"), Qs)),
    ?assertEqual(spent, ?M:check(req(~"a"), Qs)),
    ?assertEqual(refused, ?M:check(req(~"b"), Qs)),
    Again = cow_qs:parse_qs(?M:issue(req(~"a"), ?SCOPE)),
    ?assertNotEqual(Qs, Again),
    ?assertEqual({confirmed, ?SCOPE}, ?M:check(req(~"a"), Again)),
    ?assertEqual(spent, ?M:check(req(~"a"), Again)).

what_has_run_out_is_forgotten() ->
    Now = erlang:system_time(second),
    Qs = cow_qs:parse_qs(?M:issue(req(~"a"), ?SCOPE, Now + 30)),
    ?assertEqual({confirmed, ?SCOPE}, ?M:check(req(~"a"), Qs)),
    true = ets:insert(?M, [{~"old", Now - 1}, {~"older", Now - 3600}]),
    ?assertEqual(3, ets:info(?M, size)),
    ?assertEqual(spent, ?M:check(req(~"a"), Qs)),
    ?assertEqual(1, ets:info(?M, size)).

nothing_is_confirmed_without_the_table() ->
    Qs = cow_qs:parse_qs(?M:issue(req(~"a"), ?SCOPE)),
    true = ets:delete(?M),
    ?assertEqual(refused, ?M:check(req(~"a"), Qs)),
    ok = ?M:new_table(),
    ok = ?M:new_table(),
    ?assertEqual({confirmed, ?SCOPE}, ?M:check(req(~"a"), Qs)),
    ?assertEqual(spent, ?M:check(req(~"a"), Qs)).

jobs_are_told_apart_by_id_and_runs() ->
    Jobs = ?M:jobs([{9, 1}, {7, 3}, {4, 1}]),
    ?assertEqual(43, byte_size(Jobs)),
    ?assertEqual(Jobs, ?M:jobs([{4, 1}, {9, 1}, {7, 3}])),
    [
        ?assertNotEqual({Other, Jobs}, {Other, ?M:jobs(Other)})
     || Other <- [
            [{9, 1}, {7, 3}],
            [{9, 1}, {7, 3}, {4, 2}],
            [{9, 1}, {7, 3}, {5, 1}],
            [{9, 1}, {7, 31}, {4, 1}],
            [{97, 3}, {4, 1}, {1, 9}],
            []
        ]
    ].

it_covers_what_it_was_issued_for() ->
    Qs = cow_qs:parse_qs(?M:issue(req(~"a"), ?SCOPE)),
    [
        ?assertEqual(
            {Name, Value, refused},
            {Name, Value, ?M:check(req(~"a"), lists:keystore(Name, 1, Qs, {Name, Value}))}
        )
     || {Name, Value} <- [
            {~"from", ~"29"},
            {~"from", ~"31"},
            {~"from", ~"3"},
            {~"through", ~"42"},
            {~"through", ~"410"},
            {~"through", ~"29"},
            {~"count", ~"8"},
            {~"count", ~"70"},
            {~"jobs", binary:copy(~"b", 43)},
            {~"nonce", binary:copy(~"b", 12)},
            {~"expires", ~"99999999999"},
            {~"confirm", binary:copy(~"A", 43)}
        ]
    ],
    Swapped = ?M:issue(req(~"a"), (scope())#{from := 7, through := 30}),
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
            true = ets:delete_all_objects(?M),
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
     || Name <- [~"from", ~"through", ~"count", ~"expires"],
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
                {Value, refused},
                {Value, ?M:check(req(~"a"), lists:keystore(~"jobs", 1, Qs, {~"jobs", Value}))}
            )
         || Value <- [true, ~"", ~"short", binary:copy(~"a", 42), binary:copy(~"a", 44)]
        ] ++
        [
            ?assertEqual(
                {Value, refused},
                {Value, ?M:check(req(~"a"), lists:keystore(~"nonce", 1, Qs, {~"nonce", Value}))}
            )
         || Value <- [true, ~"", binary:copy(~"a", 11), binary:copy(~"a", 13)]
        ] ++
        [
            ?assertEqual(
                {Name, refused},
                {Name, ?M:check(req(~"a"), [Pair || {Key, _Value} = Pair <- Qs, Key =/= Name])}
            )
         || Name <- [~"nonce", ~"from", ~"through", ~"count", ~"jobs", ~"expires"]
        ].

scope() ->
    ?SCOPE.

req(Token) ->
    #{headers => #{~"x-csrf-token" => binary:copy(Token, 43)}}.
