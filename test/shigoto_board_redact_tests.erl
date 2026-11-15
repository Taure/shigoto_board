-module(shigoto_board_redact_tests).
-include_lib("eunit/include/eunit.hrl").

-define(M, shigoto_board_redact).
-define(SECRET, ~"hunter2-s3cr3t").

redact_test_() ->
    {foreach, fun() -> application:set_env(shigoto_board, prefix, ~"/shigoto") end, fun cleanup/1, [
            fun default_keys_are_masked_at_any_depth/0,
            fun decoded_maps_are_masked_too/0,
            fun other_values_are_kept/0,
            fun unreadable_args_are_not_shown/0,
            fun ciphertext_is_never_shown/0,
            fun everything_is_hidden_while_encryption_is_on/0,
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

everything_is_hidden_when_shigoto_cannot_say() ->
    meck:new(shigoto_crypto, [non_strict, no_link]),
    meck:expect(shigoto_crypto, is_enabled, fun() -> error(undef) end),
    try
        ?assertMatch(
            #{args := ~"[encrypted]", meta := ~"[encrypted]"},
            ?M:job(#{args => ~"{\"x\":1}", meta => ~"{}"})
        )
    after
        meck:unload(shigoto_crypto)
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
        {<<"password=", 255, 254, " rest">>, ~"password=[redacted] rest"}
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
