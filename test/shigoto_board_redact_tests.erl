-module(shigoto_board_redact_tests).
-include_lib("eunit/include/eunit.hrl").

-define(M, shigoto_board_redact).
-define(SECRET, ~"hunter2-s3cr3t").

redact_test_() ->
    {foreach, fun() -> application:set_env(shigoto_board, prefix, ~"/shigoto") end, fun cleanup/1, [
            fun default_keys_are_masked_at_any_depth/0,
            fun the_default_names/0,
            fun a_short_name_matches_a_whole_word/0,
            fun a_name_in_text_is_matched_as_a_key_is/0,
            fun tags_are_scanned_like_text/0,
            fun tags_are_hidden_where_everything_is/0,
            fun a_hook_decides_about_tags/0,
            fun a_long_tag_is_cut/0,
            fun the_job_page_shows_masked_tags/0,
            fun decoded_maps_are_masked_too/0,
            fun other_values_are_kept/0,
            fun unreadable_args_are_not_shown/0,
            fun ciphertext_is_never_shown/0,
            fun everything_is_hidden_while_encryption_is_on/0,
            fun an_encrypted_job_is_hidden_without_the_key/0,
            fun everything_is_hidden_when_shigoto_cannot_say/0,
            fun configured_keys_replace_the_defaults/0,
            fun an_empty_list_turns_masking_off/0,
            fun all_hides_everything/0,
            fun a_bad_setting_hides_everything/0,
            fun a_hook_decides/0,
            fun a_failing_hook_hides_everything/0,
            fun errors_in_any_shape/0,
            fun shigotos_own_meta_keys_are_not_shown/0,
            fun the_pages_show_the_masked_job/0
        ]}.

cleanup(_) ->
    application:unset_env(shigoto_board, prefix),
    application:unset_env(shigoto_board, redact),
    application:unset_env(shigoto, encryption_key).

default_keys_are_masked_at_any_depth() ->
    Args = json(#{
        ~"password" => ?SECRET,
        ~"user" => #{~"Api_Key" => ?SECRET, ~"name" => ~"ada"},
        ~"headers" => [#{~"Authorization" => ?SECRET}, #{~"accept" => ~"*/*"}],
        ~"refreshToken" => ?SECRET,
        ~"client_secret" => #{~"nested" => ?SECRET},
        ~"SESSION_COOKIE" => ?SECRET,
        ~"credentials" => [?SECRET],
        ~"passwd" => ?SECRET
    }),
    #{args := Shown, meta := Meta} = ?M:job(#{args => Args, meta => Args}),
    ?assertEqual(nomatch, binary:match(Shown, ?SECRET)),
    ?assertEqual(Shown, Meta),
    ?assertEqual(
        #{
            ~"password" => ~"[redacted]",
            ~"user" => #{~"Api_Key" => ~"[redacted]", ~"name" => ~"ada"},
            ~"headers" => [#{~"Authorization" => ~"[redacted]"}, #{~"accept" => ~"*/*"}],
            ~"refreshToken" => ~"[redacted]",
            ~"client_secret" => ~"[redacted]",
            ~"SESSION_COOKIE" => ~"[redacted]",
            ~"credentials" => ~"[redacted]",
            ~"passwd" => ~"[redacted]"
        },
        json:decode(Shown)
    ).

the_default_names() ->
    Masked = [
        ~"pwd",
        ~"db_pwd",
        ~"passphrase",
        ~"jwt",
        ~"id_jwt",
        ~"session",
        ~"sessionId",
        ~"signature",
        ~"x_signature",
        ~"private",
        ~"privateKey",
        ~"otp",
        ~"otp_code",
        ~"cvv",
        ~"card_cvv",
        ~"ssn",
        ~"SSN",
        ~"iban",
        ~"customerIban",
        ~"pin",
        ~"pass",
        ~"apikey"
    ],
    Kept = [~"email", ~"card", ~"discarded", ~"shipping", ~"bypass", ~"name"],
    Args = #{Key => ?SECRET || Key <- Masked ++ Kept},
    ?assertEqual(
        maps:merge(
            #{Key => ~"[redacted]" || Key <- Masked},
            #{Key => ?SECRET || Key <- Kept}
        ),
        json:decode(maps:get(args, ?M:job(#{args => json(Args)})))
    ),
    #{errors := [#{~"error" := Text}]} = ?M:job(#{
        errors => [
            #{
                ~"attempt" => 1,
                ~"error" =>
                    <<"otp=", ?SECRET/binary, " jwt: ", ?SECRET/binary, " email=ada@example.com">>
            }
        ]
    }),
    ?assertEqual(~"otp=[redacted] jwt: [redacted] email=ada@example.com", Text).

%% The table of `m:shigoto_board_redact`, and what else the rule says.
a_short_name_matches_a_whole_word() ->
    Shown = [
        ~"className",
        ~"processName",
        ~"keyword",
        ~"monkey",
        ~"turkey",
        ~"keyboard",
        ~"footprint",
        ~"bypass",
        ~"compass",
        ~"shipping",
        ~"spinner",
        ~"hotspot",
        ~"assn"
    ],
    Masked = [
        ~"ssn",
        ~"SSN",
        ~"user_ssn",
        ~"userSsn",
        ~"USER-SSN",
        ~"pwd",
        ~"db_pwd",
        ~"otp",
        ~"otp2",
        ~"cvv",
        ~"iban",
        ~"customerIban",
        ~"key",
        ~"api_key",
        ~"apiKey",
        ~"APIKey",
        ~"x-api-key",
        ~"unique_key",
        ~"signing.key",
        ~"api_keys",
        ~"pin",
        ~"cardPin",
        ~"pins",
        ~"pass",
        ~"db pass",
        ~"jwt",
        ~"apikey",
        ~"accessToken",
        ~"clientsecret",
        ~"password_hash",
        ~"max_tokens",
        ~"sessions_count"
    ],
    Args = #{Key => ?SECRET || Key <- Shown ++ Masked},
    Expected = maps:merge(
        #{Key => ?SECRET || Key <- Shown}, #{Key => ~"[redacted]" || Key <- Masked}
    ),
    ?assertEqual(Expected, maps:get(args, ?M:job(#{args => Args}))),
    ?assertEqual(Expected, json:decode(maps:get(meta, ?M:job(#{meta => json(Args)})))),
    ?assertEqual(
        #{ssn => ~"[redacted]", 'apiKey' => ~"[redacted]", 'className' => ?SECRET},
        maps:get(
            args, ?M:job(#{args => #{ssn => ?SECRET, 'apiKey' => ?SECRET, 'className' => ?SECRET}})
        )
    ),
    application:set_env(shigoto_board, redact, [~"id", ~"ref_no", ~"a1"]),
    ?assertEqual(
        #{
            ~"id" => ~"[redacted]",
            ~"user_id" => ~"[redacted]",
            ~"ids" => ~"[redacted]",
            ~"video" => ?SECRET,
            ~"idle" => ?SECRET,
            ~"pref_note" => ~"[redacted]",
            ~"xref_no" => ~"[redacted]",
            ~"ba1b" => ~"[redacted]"
        },
        maps:get(
            args,
            ?M:job(#{
                args =>
                    #{
                        Key => ?SECRET
                     || Key <- [
                            ~"id",
                            ~"user_id",
                            ~"ids",
                            ~"video",
                            ~"idle",
                            ~"pref_note",
                            ~"xref_no",
                            ~"ba1b"
                        ]
                    }
            })
        )
    ).

a_name_in_text_is_matched_as_a_key_is() ->
    S = ?SECRET,
    Cases = [
        {~"turkey=5 hockey: 3 keyboard=us monkey => 1", same},
        {~"className: \"Mailer\", footprint=12", same},
        {<<"api_key=", S/binary, " next">>, ~"api_key=[redacted] next"},
        {<<"apiKey => \"", S/binary, "\"">>, ~"apiKey => [redacted]"},
        {<<"x-api-key: ", S/binary>>, ~"x-api-key: [redacted]"},
        {<<"user.pin=", S/binary, ", ok">>, ~"user.pin=[redacted], ok"},
        {<<"PIN = ", S/binary>>, ~"PIN = [redacted]"},
        {<<"pins: ", S/binary>>, ~"pins: [redacted]"},
        {<<"spinner=", S/binary>>, same},
        {<<"max_tokens=", S/binary>>, ~"max_tokens=[redacted]"},
        {<<"said:\\npin=", S/binary>>, ~"said:\\npin=[redacted]"},
        {<<"said:\\tkey: ", S/binary>>, ~"said:\\tkey: [redacted]"}
    ],
    [
        ?assertEqual(
            {In, [#{~"attempt" => ~"?", ~"error" => expected(In, Out)}]},
            {In, maps:get(errors, ?M:job(#{errors => [In]}))}
        )
     || {In, Out} <- Cases
    ].

expected(In, same) -> In;
expected(_In, Out) -> Out.

tags_are_scanned_like_text() ->
    Tags = [
        ~"tenant:acme",
        <<"token=", ?SECRET/binary>>,
        <<"Bearer ", ?SECRET/binary>>,
        <<"api_key: ", ?SECRET/binary>>,
        ~"ada@example.com",
        7,
        null
    ],
    Shown = [
        ~"tenant:acme",
        ~"token=[redacted]",
        ~"Bearer [redacted]",
        ~"api_key: [redacted]",
        ~"ada@example.com",
        7,
        null
    ],
    ?assertEqual(Shown, maps:get(tags, ?M:job(#{tags => Tags}))),
    ?assertEqual(Shown, maps:get(tags, ?M:job(#{tags => json(Tags)}))),
    ?assertEqual(
        ~"token=[redacted] and more",
        maps:get(tags, ?M:job(#{tags => <<"token=", ?SECRET/binary, " and more">>}))
    ),
    ?assertEqual(
        ~"\"token=[redacted]", maps:get(tags, ?M:job(#{tags => <<"\"token=", ?SECRET/binary>>}))
    ),
    ?assertEqual([], maps:get(tags, ?M:job(#{tags => []}))),
    ?assertEqual(7, maps:get(tags, ?M:job(#{tags => 7}))),
    ?assertNot(is_map_key(tags, ?M:job(#{}))),
    application:set_env(shigoto_board, redact, []),
    ?assertEqual(Tags, maps:get(tags, ?M:job(#{tags => Tags}))).

tags_are_hidden_where_everything_is() ->
    Tags = [~"tenant:acme", <<"customer:", ?SECRET/binary>>],
    Hidden = fun() ->
        [
            ?assertEqual(
                {Given, [~"[redacted]"]}, {Given, maps:get(tags, ?M:job(#{tags => Given}))}
            )
         || Given <- [Tags, json(Tags), ?SECRET, 7]
        ],
        ?assertEqual([], maps:get(tags, ?M:job(#{tags => []}))),
        ?assertEqual(~"[]", maps:get(tags, ?M:job(#{tags => ~"[]"}))),
        ?assertNot(is_map_key(tags, ?M:job(#{})))
    end,
    application:set_env(shigoto_board, redact, all),
    Hidden(),
    application:set_env(shigoto_board, redact, {shigoto_board_test_redact, crash}),
    Hidden(),
    application:unset_env(shigoto_board, redact),
    application:set_env(shigoto, encryption_key, crypto:strong_rand_bytes(32)),
    Hidden().

a_hook_decides_about_tags() ->
    Tags = [<<"token=", ?SECRET/binary>>],
    application:set_env(shigoto_board, redact, {shigoto_board_test_redact, as_is}),
    ?assertEqual(Tags, maps:get(tags, ?M:job(#{tags => Tags}))).

a_long_tag_is_cut() ->
    Long = binary:copy(~"t", 5000),
    [
        begin
            application:set_env(shigoto_board, redact, Setting),
            [Short, Cut] = maps:get(tags, ?M:job(#{tags => [~"short", Long]})),
            ?assertEqual({Setting, ~"short"}, {Setting, Short}),
            ?assertEqual(
                {Setting, <<(binary:copy(~"t", 256))/binary, " ... [5000 bytes, cut]">>},
                {Setting, Cut}
            )
        end
     || Setting <- [[], [~"password"], {shigoto_board_test_redact, as_is}]
    ],
    application:set_env(shigoto_board, redact, []),
    Html = iolist_to_binary(
        shigoto_board_html:jobs_html(
            [
                #{
                    id => 1,
                    state => ~"available",
                    tags => [binary:copy(~"t", 200) || _ <- lists:seq(1, 100)]
                }
            ],
            #{page => 1}
        )
    ),
    ?assert(byte_size(Html) < 10000, byte_size(Html)),
    ?assertNotEqual(nomatch, binary:match(Html, ~" ... [20198 bytes, cut]")).

the_job_page_shows_masked_tags() ->
    Job = #{
        id => 1,
        state => ~"available",
        tags => [~"tenant:acme", <<"token=", ?SECRET/binary>>]
    },
    Html = iolist_to_binary(shigoto_board_html:jobs_html([Job], #{page => 1})),
    ?assertEqual(nomatch, binary:match(Html, ?SECRET)),
    ?assertNotEqual(nomatch, binary:match(Html, ~"tenant:acme, token=[redacted]")),
    application:set_env(shigoto_board, redact, all),
    Hidden = iolist_to_binary(shigoto_board_html:jobs_html([Job], #{page => 1})),
    ?assertEqual(nomatch, binary:match(Hidden, ~"acme")),
    ?assertNotEqual(nomatch, binary:match(Hidden, ~"Tags:</span> <span>[redacted]</span>")).

decoded_maps_are_masked_too() ->
    Job = ?M:job(#{args => #{~"token" => ?SECRET, secret => ?SECRET, ~"n" => 1}}),
    ?assertEqual(
        #{~"token" => ~"[redacted]", secret => ~"[redacted]", ~"n" => 1}, maps:get(args, Job)
    ).

other_values_are_kept() ->
    Args = #{
        ~"user_id" => 42,
        ~"email" => ~"ada@example.com",
        ~"ok" => true,
        ~"ratio" => 0.5,
        ~"none" => null,
        ~"list" => [1, ~"two", [3]]
    },
    Job = #{id => 7, worker => ~"w", args => json(Args), meta => ~"{}", tags => [~"a"]},
    Shown = ?M:job(Job),
    ?assertEqual(Args, json:decode(maps:get(args, Shown))),
    ?assertEqual(Job#{errors => []}, Shown#{args := maps:get(args, Job)}),
    ?assertEqual(#{errors => []}, ?M:job(#{})).

unreadable_args_are_not_shown() ->
    ?assertMatch(
        #{args := ~"[redacted]", meta := ~"[redacted]"},
        ?M:job(#{args => <<"password=", ?SECRET/binary>>, meta => <<255, 254>>})
    ).

ciphertext_is_never_shown() ->
    application:set_env(shigoto, encryption_key, crypto:strong_rand_bytes(32)),
    Ciphertext = shigoto_crypto:encrypt(json(#{~"card" => ?SECRET})),
    application:unset_env(shigoto, encryption_key),
    ?assertMatch(<<"\"enc:", _/binary>>, Ciphertext),
    ?assertMatch(
        #{args := ~"[encrypted]", meta := ~"[encrypted]"},
        ?M:job(#{args => Ciphertext, meta => Ciphertext})
    ),
    Frames = #{~"payload" => json:decode(Ciphertext), ~"n" => [~"enc:AAAA", ~"enc:v2:AAAA"]},
    Masked = #{~"payload" => ~"[encrypted]", ~"n" => [~"[encrypted]", ~"[encrypted]"]},
    [
        begin
            application:set_env(shigoto_board, redact, Setting),
            ?assertMatch(
                {Setting, #{args := ~"[encrypted]", meta := ~"[encrypted]"}},
                {Setting, ?M:job(#{args => Ciphertext, meta => ~"\"enc:v2:AAAA\""})}
            ),
            ?assertEqual({Setting, Masked}, {Setting, maps:get(args, ?M:job(#{args => Frames}))}),
            ?assertEqual(
                {Setting, Masked},
                {Setting, json:decode(maps:get(meta, ?M:job(#{meta => json(Frames)})))}
            )
        end
     || Setting <- [[~"password"], [], {shigoto_board_test_redact, as_is}]
    ],
    Job = #{id => 7, worker => ~"w", state => ~"available", args => Ciphertext, meta => Ciphertext},
    Page = iolist_to_binary(shigoto_board_html:jobs_html([Job], #{page => 1})),
    ?assertEqual(nomatch, binary:match(Page, ~"enc:")),
    ?assertEqual(2, length(binary:matches(Page, ~"[encrypted]"))),
    ?assertEqual(~"[encrypted]", maps:get(args, ?M:job(#{args => ~"enc:AAAA"}))).

everything_is_hidden_while_encryption_is_on() ->
    application:set_env(shigoto, encryption_key, crypto:strong_rand_bytes(32)),
    Job = #{
        id => 7,
        args => json(#{~"plain" => ~"inserted before the key was set"}),
        meta => #{~"trace" => ~"abc"},
        errors => [#{~"attempt" => 2, ~"error" => <<"error:{badmatch,", ?SECRET/binary, "}">>}]
    },
    ?assertEqual(
        #{
            id => 7,
            args => ~"[encrypted]",
            meta => ~"[encrypted]",
            errors => [#{~"attempt" => 2, ~"error" => ~"[redacted]"}]
        },
        ?M:job(Job)
    ),
    application:set_env(shigoto_board, redact, {shigoto_board_test_redact, args_only}),
    ?assertMatch(#{args := <<"{\"plain\"", _/binary>>, errors := []}, ?M:job(Job)).

%% A node that serves the board need not hold the key the jobs were
%% encrypted with. What tells an encrypted job is the row.
an_encrypted_job_is_hidden_without_the_key() ->
    ?assertNot(shigoto_crypto:is_enabled()),
    Plain = json(#{~"note" => ~"stored before the key was set"}),
    Rest = #{
        id => 7,
        tags => [~"tenant:acme", <<"customer:", ?SECRET/binary>>],
        errors => [#{~"attempt" => 2, ~"error" => <<"error:{badmatch,", ?SECRET/binary, "}">>}]
    },
    Hidden = #{
        id => 7,
        args => ~"[encrypted]",
        meta => ~"[encrypted]",
        tags => [~"[redacted]"],
        errors => [#{~"attempt" => 2, ~"error" => ~"[redacted]"}]
    },
    [
        begin
            application:set_env(shigoto_board, redact, Setting),
            ?assertEqual(
                {Setting, Columns,
                    maps:merge(Hidden, #{Column => ~"[encrypted]" || Column := _ <- Columns})},
                {Setting, Columns, ?M:job(maps:merge(Rest, Columns))}
            )
        end
     || Setting <- [[~"password"], []],
        Columns <- [
            #{args => ~"\"enc:v2:AAAA\"", meta => ~"\"enc:v2:BBBB\""},
            #{args => ~"\"enc:AAAA\"", meta => Plain},
            #{args => Plain, meta => ~"\"enc:v2:BBBB\""},
            #{args => ~"enc:v2:AAAA", meta => #{~"note" => 1}},
            #{args => Plain, meta => Plain, result => ~"\"enc:v2:CCCC\""},
            #{args => Plain, meta => Plain, result => ~"enc:CCCC", deps_results => ~"{}"}
        ]
    ],
    application:unset_env(shigoto_board, redact),
    ?assertMatch(
        #{
            args := Plain,
            tags := [~"tenant:acme", _],
            errors := [#{~"error" := <<"error:", _/binary>>}]
        },
        ?M:job(Rest#{args => Plain, meta => #{~"nested" => ~"enc:AAAA"}, result => ~"\"done\""})
    ),
    application:set_env(shigoto_board, redact, {shigoto_board_test_redact, as_is}),
    ?assertMatch(
        #{args := ~"[encrypted]", tags := [~"tenant:acme", _]},
        ?M:job(Rest#{args => ~"\"enc:v2:AAAA\""})
    ).

everything_is_hidden_when_shigoto_cannot_say() ->
    stunt:new(shigoto_crypto, [non_strict, no_link]),
    stunt:expect(shigoto_crypto, is_enabled, fun() -> error(undef) end),
    try
        ?assertMatch(
            #{args := ~"[encrypted]", meta := ~"[encrypted]"},
            ?M:job(#{args => ~"{\"x\":1}", meta => ~"{}"})
        )
    after
        stunt:unload(shigoto_crypto)
    end.

configured_keys_replace_the_defaults() ->
    application:set_env(shigoto_board, redact, [ssn, ~"IBAN", "ignored", ~""]),
    Job = ?M:job(#{
        args => #{~"ssn" => ?SECRET, ~"customer_iban" => ?SECRET, ~"password" => ~"shown"},
        errors => [~"lookup failed for ssn=19121212-1212 password=shown"]
    }),
    ?assertEqual(
        #{~"ssn" => ~"[redacted]", ~"customer_iban" => ~"[redacted]", ~"password" => ~"shown"},
        maps:get(args, Job)
    ),
    ?assertEqual(
        [#{~"attempt" => ~"?", ~"error" => ~"lookup failed for ssn=[redacted] password=shown"}],
        maps:get(errors, Job)
    ).

an_empty_list_turns_masking_off() ->
    application:set_env(shigoto_board, redact, []),
    Job = #{
        args => #{~"password" => ?SECRET, ~"blob" => ~"enc:AAAA"},
        errors => [#{~"attempt" => 1, ~"error" => <<"password=", ?SECRET/binary>>}]
    },
    ?assertEqual(
        Job#{args := #{~"password" => ?SECRET, ~"blob" => ~"[encrypted]"}}, ?M:job(Job)
    ).

all_hides_everything() ->
    application:set_env(shigoto_board, redact, all),
    ?assertEqual(
        #{
            id => 1,
            args => ~"[redacted]",
            meta => ~"[redacted]",
            errors => [#{~"attempt" => 3, ~"error" => ~"[redacted]"}]
        },
        ?M:job(#{id => 1, args => ~"{\"x\":1}", errors => [#{attempt => 3, error => ~"boom"}]})
    ).

a_bad_setting_hides_everything() ->
    [
        begin
            application:set_env(shigoto_board, redact, Setting),
            ?assertMatch(
                {Setting, #{args := ~"[redacted]", meta := ~"[redacted]"}},
                {Setting, ?M:job(#{args => ~"{\"x\":1}"})}
            )
        end
     || Setting <- [none, false, ~"password", {a, b, c}, 7, {~"m", ~"f"}]
    ].

a_hook_decides() ->
    application:set_env(shigoto_board, redact, {shigoto_board_test_redact, args_only}),
    Job = #{args => #{~"password" => ?SECRET}, meta => #{~"m" => 1}, errors => [~"e"]},
    ?assertEqual(Job#{meta := ~"{}", errors := []}, ?M:job(Job)).

a_failing_hook_hides_everything() ->
    [
        begin
            application:set_env(shigoto_board, redact, Hook),
            ?assertEqual(
                {Hook, #{
                    args => ~"[redacted]",
                    meta => ~"[redacted]",
                    errors => [#{~"attempt" => ~"?", ~"error" => ~"[redacted]"}]
                }},
                {Hook, ?M:job(#{args => #{~"password" => ?SECRET}, errors => [?SECRET]})}
            )
        end
     || Hook <- [
            {shigoto_board_test_redact, crash},
            {shigoto_board_test_redact, not_a_job},
            {shigoto_board_test_redact, missing},
            {no_such_module, f}
        ]
    ].

errors_in_any_shape() ->
    Text = <<"error:{badmatch,#{<<\"password\">> => <<\"", ?SECRET/binary, "\">>}}">>,
    Expected = ~"error:{badmatch,#{<<\"password\">> => [redacted]}}",
    ?assertEqual(
        [#{~"attempt" => 1, ~"error" => Expected, ~"at" => ~"now"}],
        maps:get(errors, ?M:job(#{errors => json([#{attempt => 1, error => Text, at => ~"now"}])}))
    ),
    ?assertEqual(
        [#{~"attempt" => 2, ~"error" => Expected}],
        maps:get(errors, ?M:job(#{errors => [#{attempt => 2, error => Text}]}))
    ),
    ?assertEqual(
        [#{~"attempt" => ~"?", ~"error" => ~"{token,[redacted]}"}],
        maps:get(errors, ?M:job(#{errors => [{token, binary_to_list(?SECRET)}]}))
    ),
    [
        ?assertEqual({Errors, []}, {Errors, maps:get(errors, ?M:job(#{errors => Errors}))})
     || Errors <- [~"not json", ~"{}", undefined, 7, <<255>>]
    ].

shigotos_own_meta_keys_are_not_shown() ->
    Own = #{
        ~"_shigoto_deps" => [41, 42],
        ~"_shigoto_carrier" => #{~"traceparent" => ?SECRET},
        ~"_shigoto_later" => ?SECRET
    },
    Kept = #{~"trace" => ~"abc", ~"nested" => #{~"_shigoto_deps" => ~"not shigoto's"}},
    Meta = maps:merge(Own, Kept),
    [
        begin
            application:set_env(shigoto_board, redact, Setting),
            ?assertEqual(
                {Setting, Kept},
                {Setting, json:decode(maps:get(meta, ?M:job(#{meta => json(Meta)})))}
            ),
            ?assertEqual({Setting, Kept}, {Setting, maps:get(meta, ?M:job(#{meta => Meta}))}),
            ?assertEqual(
                {Setting, #{note => 1}},
                {Setting, maps:get(meta, ?M:job(#{meta => #{'_shigoto_deps' => [1], note => 1}}))}
            )
        end
     || Setting <- [[], [~"password"], {shigoto_board_test_redact, as_is}]
    ],
    application:set_env(shigoto_board, redact, {shigoto_board_test_redact, as_is}),
    [
        ?assertEqual(
            {Untouched, Untouched}, {Untouched, maps:get(meta, ?M:job(#{meta => Untouched}))}
        )
     || Untouched <- [~"{\"a\": 1}", ~"[redacted]", ~"\"text\"", <<255, 254>>, 7, undefined]
    ],
    ?assertEqual(#{args => #{~"_shigoto_deps" => 1}}, ?M:job(#{args => #{~"_shigoto_deps" => 1}})).

error_text_test_() ->
    S = ?SECRET,
    Cases = [
        {<<"{\"password\":\"", S/binary, "\",\"n\":1}">>, ~"{\"password\":[redacted],\"n\":1}"},
        {<<"{\\\"api_key\\\":\\\"", S/binary, "\\\"}">>, ~"{\\\"api_key\\\":[redacted]}"},
        {<<"#{token => \"", S/binary, "\",n => 1}">>, ~"#{token => [redacted],n => 1}"},
        {<<"#{secret := <<\"", S/binary, "\">>}">>, ~"#{secret := [redacted]}"},
        {<<"#{secret => <<1,2,3>>,n => 1}">>, ~"#{secret => [redacted],n => 1}"},
        {<<"[{password,\"", S/binary, "\"},{n,1}]">>, ~"[{password,[redacted]},{n,1}]"},
        {<<"[{<<\"token\">>,<<\"", S/binary, "\">>}]">>, ~"[{<<\"token\">>,[redacted]}]"},
        {
            <<"GET /cb?access_token=", S/binary, "&state=1">>,
            ~"GET /cb?access_token=[redacted]&state=1"
        },
        {<<"Authorization: Bearer ", S/binary>>, ~"Authorization: [redacted] [redacted]"},
        {
            <<"sent header basic ", S/binary, " to upstream">>,
            ~"sent header basic [redacted] to upstream"
        },
        {<<"PASSWORD = '", S/binary, "' rejected">>, ~"PASSWORD = [redacted] rejected"},
        {<<"db_password: ", S/binary, ", host: db">>, ~"db_password: [redacted], host: db"},
        {~"error:{invalid_token,expired}", ~"error:{invalid_token,expired}"},
        {~"error:{badkey,name}", ~"error:{badkey,name}"},
        {
            ~"exit:{timeout,{gen_server,call,[db,get]}}",
            ~"exit:{timeout,{gen_server,call,[db,get]}}"
        },
        {~"", ~""},
        {<<"password=", 255, 254, " rest">>, ~"password=[redacted] rest"},
        {
            <<"{\\\"password\\\":\\\"correct horse ", S/binary, "\\\"}">>,
            ~"{\\\"password\\\":[redacted]}"
        },
        {
            <<"{\\\"password\\\":\\\"a\\\\\\\"b ", S/binary, "\\\",\\\"n\\\":1}">>,
            ~"{\\\"password\\\":[redacted],\\\"n\\\":1}"
        },
        {
            <<"{\\\"token\\\":\\\"ends in a backslash\\\\\\\\\\\",\\\"n\\\":\\\"", S/binary,
                "\\\"}">>,
            <<"{\\\"token\\\":[redacted],\\\"n\\\":\\\"", S/binary, "\\\"}">>
        },
        {
            <<"{\\\\\\\"password\\\\\\\":\\\\\\\"printed twice ", S/binary, "\\\\\\\"}">>,
            ~"{\\\\\\\"password\\\\\\\":[redacted]}"
        },
        {
            <<"[{<<\\\"token\\\">>,<<\\\"two words ", S/binary, "\\\">>}]">>,
            ~"[{<<\\\"token\\\">>,[redacted]}]"
        },
        {
            <<"connect failed for postgres://app:", S/binary, "@db.internal/prod">>,
            ~"connect failed for postgres://app:[redacted]@db.internal/prod"
        },
        {
            <<"GET https://u:", S/binary, "@host.example/x?y=1 failed">>,
            ~"GET https://u:[redacted]@host.example/x?y=1 failed"
        },
        {
            <<"clone of https://", S/binary, "@git.example/o/r failed">>,
            ~"clone of https://[redacted]@git.example/o/r failed"
        },
        {
            <<"redis://:", S/binary, "@cache:6379/0">>,
            ~"redis://:[redacted]@cache:6379/0"
        },
        {
            <<"amqp://app:p@", S/binary, "@mq:5672">>,
            ~"amqp://app:[redacted]@mq:5672"
        },
        {
            <<"{dsn,\"postgres://app:", S/binary, "@db/prod\"}">>,
            ~"{dsn,\"postgres://app:[redacted]@db/prod\"}"
        },
        {
            ~"see https://example.com:8443/path and mail ada@example.com",
            ~"see https://example.com:8443/path and mail ada@example.com"
        },
        {~"http://localhost:4000/a?b=c", ~"http://localhost:4000/a?b=c"},
        {~"postgres://app:@db/prod", ~"postgres://app:@db/prod"},
        {~"ends with ://", ~"ends with ://"}
    ],
    [
        {binary_to_list(iolist_to_binary(io_lib:format(~"~0p", [In]))), fun() ->
            ?assertEqual(
                [#{~"attempt" => ~"?", ~"error" => Out}],
                maps:get(errors, ?M:job(#{errors => [In]}))
            ),
            ?assertEqual(#{~"note" => Out}, maps:get(args, ?M:job(#{args => #{~"note" => In}})))
        end}
     || {In, Out} <- Cases
    ].

the_pages_show_the_masked_job() ->
    Job = #{
        id => 7,
        worker => ~"mailer",
        queue => ~"default",
        state => ~"discarded",
        args => json(#{~"to" => ~"ada@example.com", ~"smtp_password" => ?SECRET}),
        meta => json(#{~"session_token" => ?SECRET}),
        errors => [#{~"attempt" => 1, ~"error" => <<"auth failed: password=", ?SECRET/binary>>}]
    },
    Jobs = iolist_to_binary(shigoto_board_html:jobs_html([Job], #{page => 1})),
    Dlq = iolist_to_binary(shigoto_board_html:dlq_html([Job])),
    [?assertEqual(nomatch, binary:match(Html, ?SECRET)) || Html <- [Jobs, Dlq]],
    ?assertNotEqual(nomatch, binary:match(Jobs, ~"ada@example.com")),
    ?assertNotEqual(
        nomatch, binary:match(Jobs, ~"&quot;smtp_password&quot;:&quot;[redacted]&quot;")
    ),
    ?assertNotEqual(
        nomatch, binary:match(Jobs, ~"&quot;session_token&quot;:&quot;[redacted]&quot;")
    ),
    ?assertNotEqual(nomatch, binary:match(Jobs, ~"auth failed: password=[redacted]")),
    ?assertNotEqual(nomatch, binary:match(Dlq, ~"auth failed: password=[redacted]")),
    Waiting = Job#{
        meta => json(#{~"_shigoto_deps" => [4711], ~"_shigoto_carrier" => #{~"tp" => ?SECRET}})
    },
    Shown = iolist_to_binary(shigoto_board_html:jobs_html([Waiting], #{page => 1})),
    [
        ?assertEqual({Hidden, nomatch}, {Hidden, binary:match(Shown, Hidden)})
     || Hidden <- [~"_shigoto", ~"4711", ?SECRET]
    ].

json(Term) ->
    iolist_to_binary(json:encode(Term)).

%% ---------------------------------------------------------------------------
%% tags
%% ---------------------------------------------------------------------------

many_tags_test_() ->
    {setup, fun() -> application:set_env(shigoto_board, prefix, ~"/shigoto") end, fun cleanup/1, [
        {timeout, 120, fun a_job_with_very_many_tags_costs_what_the_shown_ones_cost/0},
        fun at_most_256_tags_are_shown/0,
        fun the_bound_on_tags_holds_whoever_decided_what_is_shown/0
    ]}.

a_job_with_very_many_tags_costs_what_the_shown_ones_cost() ->
    Job = fun(Tags) ->
        #{
            id => 1,
            state => ~"available",
            tags => [<<"t", (integer_to_binary(N))/binary>> || N <- lists:seq(1, Tags)]
        }
    end,
    {Few, Small} = rendered(Job(256)),
    {Many, Large} = rendered(Job(200000)),
    ?assert(Many < 4 * Few + 1_000_000, #{few => Few, many => Many}),
    ?assert(byte_size(Large) < byte_size(Small) + 100, {byte_size(Small), byte_size(Large)}),
    ?assertNotEqual(nomatch, binary:match(Large, ~"t255, t256 and 199744 more</span>")),
    ?assertEqual(nomatch, binary:match(Large, ~"t257")),
    ?assertEqual(nomatch, binary:match(Small, ~" more</span>")).

rendered(Job) ->
    Parent = self(),
    {Worker, Monitor} = spawn_monitor(fun() ->
        {reductions, Before} = process_info(self(), reductions),
        Html = iolist_to_binary(shigoto_board_html:jobs_html([Job], #{page => 1})),
        {reductions, After} = process_info(self(), reductions),
        Parent ! {rendered, self(), After - Before, Html}
    end),
    receive
        {rendered, Worker, Used, Html} ->
            erlang:demonitor(Monitor, [flush]),
            {Used, Html};
        {'DOWN', Monitor, process, Worker, Reason} ->
            error({render_failed, Reason})
    after 100000 -> error(render_did_not_finish)
    end.

at_most_256_tags_are_shown() ->
    Tags = [integer_to_binary(N) || N <- lists:seq(1, 300)],
    Shown = lists:sublist(Tags, 256),
    ?assertMatch(#{tags := Shown, more_tags := 44}, ?M:job(#{tags => Tags})),
    ?assertMatch(#{tags := Shown, more_tags := 44}, ?M:job(#{tags => json(Tags)})),
    Exactly = ?M:job(#{tags => Shown}),
    ?assertEqual(Shown, maps:get(tags, Exactly)),
    ?assertNot(is_map_key(more_tags, Exactly)),
    ?assertNot(is_map_key(more_tags, ?M:job(#{tags => [~"a"], more_tags => 7}))),
    ?assertNot(is_map_key(more_tags, ?M:job(#{more_tags => 7}))).

the_bound_on_tags_holds_whoever_decided_what_is_shown() ->
    Tags = [integer_to_binary(N) || N <- lists:seq(1, 300)],
    [
        begin
            application:set_env(shigoto_board, redact, Setting),
            ?assertMatch(
                {Setting, #{tags := [~"1" | _], more_tags := 44}},
                {Setting, ?M:job(#{tags => Tags})}
            ),
            ?assertEqual({Setting, 256}, {Setting, length(maps:get(tags, ?M:job(#{tags => Tags})))})
        end
     || Setting <- [[], [~"password"], {shigoto_board_test_redact, as_is}]
    ],
    application:set_env(shigoto_board, redact, all),
    Hidden = ?M:job(#{tags => Tags, more_tags => 7}),
    ?assertEqual([~"[redacted]"], maps:get(tags, Hidden)),
    ?assertNot(is_map_key(more_tags, Hidden)).

%% ---------------------------------------------------------------------------
%% cost
%% ---------------------------------------------------------------------------

-define(SHAPES, [
    ~"key:<<,",
    ~"token=\"",
    ~"secret:'",
    ~"keykeykey",
    ~"password = ",
    ~"{token, \"",
    ~"bearer ",
    ~"basic  x ",
    ~"x_secret_y.z-",
    ~"token\\\"\\\"'>>  ",
    ~"cookie => <<\"a\\\"",
    ~"plain text without a name in it "
]).

work_grows_with_the_size_of_a_value_not_its_square_test_() ->
    {setup, fun() -> application:set_env(shigoto_board, prefix, ~"/shigoto") end, fun cleanup/1, [
        {timeout, 120, {binary_to_list(Shape), fun() -> linear(Shape) end}}
     || Shape <- ?SHAPES
    ]}.

linear(Shape) ->
    Small = reductions(Shape, 32 * 1024),
    Large = reductions(Shape, 128 * 1024),
    ?assert(Large < 8 * Small, #{shape => Shape, small => Small, large => Large}),
    ?assert(Large < 30_000_000, #{shape => Shape, large => Large}).

reductions(Shape, Bytes) ->
    Text = binary:copy(Shape, Bytes div byte_size(Shape)),
    Job = #{
        args => #{~"note" => Text},
        meta => json(#{~"note" => Text}),
        errors => [#{~"attempt" => 1, ~"error" => Text}]
    },
    Parent = self(),
    {Worker, Monitor} = spawn_monitor(fun() ->
        {reductions, Before} = process_info(self(), reductions),
        _ = ?M:job(Job),
        {reductions, After} = process_info(self(), reductions),
        Parent ! {reductions, self(), After - Before}
    end),
    receive
        {reductions, Worker, Used} ->
            erlang:demonitor(Monitor, [flush]),
            Used;
        {'DOWN', Monitor, process, Worker, Reason} ->
            error({redaction_failed, Reason})
    after 100000 -> error(redaction_did_not_finish)
    end.

a_long_value_is_cut_test_() ->
    {setup, fun() -> application:set_env(shigoto_board, prefix, ~"/shigoto") end, fun cleanup/1, [
        fun a_long_string_is_cut_with_a_marker/0,
        fun a_cut_never_splits_a_character/0,
        fun a_long_key_is_cut/0,
        fun keys_that_are_cut_to_the_same_text_stay_apart/0,
        fun a_cut_applies_whatever_decided_what_is_shown/0,
        fun a_page_shows_a_bounded_document/0,
        fun a_document_too_large_to_read_is_not_shown/0,
        fun a_value_is_cut_before_it_is_masked/0,
        fun a_secret_the_cut_falls_inside_of_is_masked_whole/0,
        {timeout, 120, fun a_very_large_value_costs_what_the_shown_part_costs/0}
    ]}.

a_long_string_is_cut_with_a_marker() ->
    Long = binary:copy(~"0123456789abcdef", 4096),
    #{args := #{~"blob" := Shown, ~"n" := 1}, meta := Meta} =
        ?M:job(#{
            args => #{~"blob" => Long, ~"n" => 1},
            meta => json(#{~"list" => [Long, ~"short"]})
        }),
    Marker = <<" ... [", (integer_to_binary(byte_size(Long)))/binary, " bytes, cut]">>,
    Expected = <<(binary:part(Long, 0, 2048))/binary, Marker/binary>>,
    ?assertEqual(Expected, Shown),
    ?assertEqual(#{~"list" => [Expected, ~"short"]}, json:decode(Meta)),
    Short = binary:copy(~"x", 2048),
    ?assertEqual(#{~"k" => Short}, maps:get(args, ?M:job(#{args => #{~"k" => Short}}))).

a_cut_never_splits_a_character() ->
    Long = binary:copy(~"\x{20AC}", 1000),
    #{args := #{~"blob" := Shown}} = ?M:job(#{args => #{~"blob" => <<"a", Long/binary>>}}),
    [Kept, _Marker] = binary:split(Shown, ~" ... ["),
    ?assertEqual(<<"a", (binary:copy(~"\x{20AC}", 682))/binary>>, Kept),
    ?assertEqual(Shown, unicode:characters_to_binary(Shown)).

a_long_key_is_cut() ->
    Key = binary:copy(~"k", 5000),
    #{args := Args} = ?M:job(#{args => #{Key => 1}}),
    [Shown] = maps:keys(Args),
    ?assertMatch(<<"kkkk", _/binary>>, Shown),
    ?assert(is_binary(Shown) andalso byte_size(Shown) < 300).

keys_that_are_cut_to_the_same_text_stay_apart() ->
    Start = binary:copy(~"k", 300),
    Keys = [<<Start/binary, End/binary>> || End <- [~"a", ~"b", ~"c"]],
    Nested = #{Key => Key || Key <- Keys},
    Cut = <<(binary:copy(~"k", 256))/binary, " ... [301 bytes, cut]">>,
    Expected = #{
        Cut => hd(Keys),
        <<Cut/binary, " #2">> => lists:nth(2, Keys),
        <<Cut/binary, " #3">> => lists:last(Keys)
    },
    [
        begin
            #{args := Shown} = ?M:job(#{args => As(Nested#{~"inner" => Nested, ~"short" => 1})}),
            ?assertEqual(
                {Name, Expected#{~"inner" => Expected, ~"short" => 1}}, {Name, Read(Shown)}
            )
        end
     || {Name, As, Read} <- [
            {map, fun(Map) -> Map end, fun(Map) -> Map end},
            {text, fun json/1, fun json:decode/1}
        ]
    ].

a_cut_applies_whatever_decided_what_is_shown() ->
    Long = binary:copy(~"y", 100000),
    [
        begin
            application:set_env(shigoto_board, redact, Setting),
            #{args := #{~"blob" := Shown}} = ?M:job(#{args => #{~"blob" => Long}}),
            ?assertEqual({Setting, true}, {Setting, byte_size(Shown) < 2200})
        end
     || Setting <- [[], [~"password"], {shigoto_board_test_redact, as_is}]
    ].

a_page_shows_a_bounded_document() ->
    Args = #{integer_to_binary(N) => binary:copy(~"v", 2000) || N <- lists:seq(1, 100)},
    Job = #{
        id => 7,
        worker => ~"w",
        queue => ~"default",
        state => ~"available",
        args => json(Args),
        meta => Args,
        errors => [#{~"attempt" => N, ~"error" => binary:copy(~"e", 100000)} || N <- [1, 2]]
    },
    Html = iolist_to_binary(shigoto_board_html:jobs_html([Job], #{page => 1})),
    ?assert(byte_size(Html) < 100000, byte_size(Html)),
    ?assertEqual(4, length(binary:matches(Html, ~" bytes, cut]"))),
    ?assertEqual(2, length(binary:matches(Html, ~" ... [100000 bytes, cut]"))).

a_document_too_large_to_read_is_not_shown() ->
    Large = json(#{~"blob" => binary:copy(~"v", 300000), ~"password" => ?SECRET}),
    Marker = <<"[", (integer_to_binary(byte_size(Large)))/binary, " bytes, not shown]">>,
    [
        begin
            application:set_env(shigoto_board, redact, Setting),
            ?assertMatch(
                {Setting, #{args := Marker, meta := Marker, tags := [Marker]}},
                {Setting, ?M:job(#{args => Large, meta => Large, tags => Large})}
            ),
            #{args := Decoded} = ?M:job(#{args => json:decode(Large)}),
            ?assertMatch({Setting, <<"[", _/binary>>}, {Setting, Decoded}),
            ?assertNotEqual(nomatch, binary:match(Decoded, ~" bytes, not shown]"))
        end
     || Setting <- [[], [~"password"], {shigoto_board_test_redact, as_is}]
    ],
    application:unset_env(shigoto_board, redact),
    ?assertEqual(
        [#{~"attempt" => ~"?", ~"error" => Marker}],
        maps:get(errors, ?M:job(#{errors => Large}))
    ),
    Small = json(#{~"blob" => binary:copy(~"v", 200000)}),
    ?assertMatch(#{~"blob" := _}, json:decode(maps:get(args, ?M:job(#{args => Small})))).

a_value_is_cut_before_it_is_masked() ->
    Long = <<(binary:copy(~"x", 3000))/binary, " password=", ?SECRET/binary>>,
    Cut = <<
        (binary:copy(~"x", 2048))/binary,
        " ... [",
        (integer_to_binary(byte_size(Long)))/binary,
        " bytes, cut]"
    >>,
    #{args := Args, errors := [#{~"error" := Error}, #{~"error" := Printed}]} =
        ?M:job(#{args => #{~"note" => Long}, errors => [Long, {failed, Long}]}),
    ?assertEqual(#{~"note" => Cut}, Args),
    ?assertEqual(Cut, Error),
    ?assert(byte_size(Printed) < 2200, byte_size(Printed)),
    Marked = <<
        (binary:copy(~"x", 2000))/binary,
        " password=",
        ?SECRET/binary,
        (binary:copy(~" bytes, cut] and ", 40))/binary
    >>,
    ?assertEqual(
        <<
            (binary:copy(~"x", 2000))/binary,
            " password=[redacted]",
            (binary:part(binary:copy(~" bytes, cut] and ", 40), 0, 24))/binary,
            " ... [",
            (integer_to_binary(byte_size(Marked)))/binary,
            " bytes, cut]"
        >>,
        maps:get(~"note", maps:get(args, ?M:job(#{args => #{~"note" => Marked}})))
    ).

%% Every way a secret is told from the text around it, cut at every byte of
%% the secret.
a_secret_the_cut_falls_inside_of_is_masked_whole() ->
    Secret = ~"ZQ7ZQ7ZQ7ZQ7ZQ7ZQ7",
    Forms = [
        ~"password=",
        ~"password: ",
        ~"\"password\":\"",
        ~"\\\"password\\\":\\\"",
        ~"#{token => <<\"",
        ~"{secret,\"",
        ~"api_key = '",
        ~"Authorization: Bearer ",
        ~"sent basic ",
        ~"postgres://app:",
        ~"https://",
        ~"?pin="
    ],
    [
        ?assertEqual(
            {Form, Inside, Where, nomatch},
            {Form, Inside, Where, binary:match(shown_in(Where, Text), ~"ZQ")}
        )
     || Form <- Forms,
        Inside <- lists:seq(0, byte_size(Secret) + 1),
        {Where, Limit} <- [{args, 2048}, {errors, 2048}, {tags, 256}],
        Text <- [
            <<
                (binary:copy(~"x", Limit - 1 - byte_size(Form) - Inside))/binary,
                " ",
                Form/binary,
                Secret/binary,
                "@host and more text after it"
            >>
        ]
    ].

-spec shown_in(args | errors | tags, binary()) -> binary().
shown_in(args, Text) ->
    case ?M:job(#{args => #{~"note" => Text}}) of
        #{args := #{~"note" := Shown}} when is_binary(Shown) -> Shown
    end;
shown_in(errors, Text) ->
    case ?M:job(#{errors => [Text]}) of
        #{errors := [#{~"error" := Shown}]} when is_binary(Shown) -> Shown
    end;
shown_in(tags, Text) ->
    case ?M:job(#{tags => [Text]}) of
        #{tags := [Shown]} when is_binary(Shown) -> Shown
    end.

a_very_large_value_costs_what_the_shown_part_costs() ->
    Shape = ~"key key=\"token\": postgres://a:b ",
    Job = fun(Bytes) ->
        Text = binary:copy(Shape, Bytes div byte_size(Shape)),
        #{
            id => 1,
            state => ~"available",
            args => #{~"note" => Text},
            meta => <<"{\"note\":\"", (binary:copy(~"key key= ", Bytes div 9))/binary, "\"}">>,
            tags => [Text],
            errors => [#{~"attempt" => 1, ~"error" => Text}, Text]
        }
    end,
    {Small, _} = rendered(Job(4096)),
    {Large, Html} = rendered(Job(10 * 1024 * 1024)),
    ?assert(Large < 3 * Small + 200_000, #{small => Small, large => Large}),
    ?assert(byte_size(Html) < 40000, byte_size(Html)),
    AsText = fun(Bytes) ->
        Errors = json([#{~"attempt" => 1, ~"error" => binary:copy(~"e", Bytes)}]),
        #{
            id => 1,
            state => ~"available",
            tags => json([binary:copy(~"t", Bytes)]),
            errors => Errors
        }
    end,
    {SmallText, _} = rendered(AsText(100000)),
    {LargeText, _} = rendered(AsText(10 * 1024 * 1024)),
    ?assert(LargeText < SmallText + 200_000, #{small => SmallText, large => LargeText}).
