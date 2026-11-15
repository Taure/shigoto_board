-module(shigoto_board_redact).
-moduledoc """
Decides what of a job's `args`, `meta` and error text the board shows.

Job arguments routinely carry credentials and personal data, and error text is
the printed crash reason, which can repeat them. Everyone who can open the
board would see them, so `job/1` is applied to every job before it is rendered.
What it does follows the `redact` application env:

- a list of key names (default `password`, `passwd`, `secret`, `token`,
  `authorization`, `credential`, `cookie`, `key`): in `args` and `meta` the
  value of every key whose name contains one of them, at any depth and
  whatever the case, becomes `[redacted]`. String values and error text are
  scanned for the same names followed by `=`, `:`, `=>` or `:=` and a value,
  and for `Bearer`/`Basic` credentials. `[]` turns masking off.
- `all`: `args`, `meta` and error text are never shown.
- `{Module, Function}`: `Module:Function(Job)` returns the job to show and
  nothing else is masked. If it fails, nothing is shown.

Independently of that setting:

- the `meta` keys Shigoto keeps for itself, those that start with `_shigoto`
  (`_shigoto_deps`, `_shigoto_carrier`), are not shown, also not by a hook;
- a value Shigoto has encrypted is shown as `[encrypted]`, never as
  ciphertext, also when a hook returns it;
- while Shigoto has an encryption key configured the host has declared job
  arguments sensitive, so `args` and `meta` are shown as `[encrypted]` and
  error text as `[redacted]` (it is stored unencrypted and can quote the
  decrypted arguments). Only a `{Module, Function}` hook overrides this.

Matching is by name, so it is a safety net, not a guarantee: a secret stored
under an unremarkable key is shown. Use `all` or a hook when that matters.
""".

-export([job/1]).

-type pattern() :: none | {re:mp(), re:mp(), re:mp()}.

-define(REDACTED, ~"[redacted]").
-define(ENCRYPTED, ~"[encrypted]").

-doc "The job as the board may show it.".
-spec job(map()) -> map().
job(Job) ->
    without_own_keys(without_frames(redacted(Job))).

-spec redacted(map()) -> map().
redacted(Job) ->
    case shigoto_board:redact() of
        {callback, {Module, Function}} ->
            try Module:Function(Job) of
                Shown when is_map(Shown) -> Shown;
                _ -> hidden(Job, ?REDACTED)
            catch
                _:_ -> hidden(Job, ?REDACTED)
            end;
        all ->
            hidden(Job, ?REDACTED);
        {keys, Keys} ->
            case encryption_enabled() of
                true -> hidden(Job, ?ENCRYPTED);
                false -> masked(Job, Keys)
            end
    end.

%% A frame is ciphertext whoever decided what is shown, at any depth of `args`
%% and `meta`, as JSON text or decoded.
-spec without_frames(map()) -> map().
without_frames(Job) ->
    maps:merge(
        Job,
        #{
            Field => unframed(Value)
         || Field := Value <- maps:with([args, meta], Job)
        }
    ).

-spec unframed(term()) -> term().
unframed(<<"enc:", _/binary>>) ->
    ?ENCRYPTED;
unframed(Text) when is_binary(Text) ->
    try json:decode(Text) of
        Decoded ->
            case frames_masked(Decoded) of
                Decoded -> Text;
                ?ENCRYPTED -> ?ENCRYPTED;
                Masked -> iolist_to_binary(json:encode(Masked, fun json:encode_value/2))
            end
    catch
        _:_ -> Text
    end;
unframed(Value) ->
    frames_masked(Value).

-spec frames_masked(term()) -> term().
frames_masked(Map) when is_map(Map) ->
    #{Key => frames_masked(Value) || Key := Value <- Map};
frames_masked(List) when is_list(List) ->
    [frames_masked(Value) || Value <- List];
frames_masked(<<"enc:", _/binary>>) ->
    ?ENCRYPTED;
frames_masked(Other) ->
    Other.

%% Shigoto keeps what it needs itself in `meta`, under keys that start with
%% `_shigoto`: the ids a job waits for, the context a propagator carries.
-spec without_own_keys(map()) -> map().
without_own_keys(#{meta := Meta} = Job) ->
    Job#{meta := visible_meta(Meta)};
without_own_keys(Job) ->
    Job.

-spec visible_meta(term()) -> term().
visible_meta(Meta) when is_map(Meta) ->
    #{Key => Value || Key := Value <- Meta, not is_own_key(Key)};
visible_meta(Meta) when is_binary(Meta) ->
    try json:decode(Meta) of
        Decoded when is_map(Decoded) ->
            case visible_meta(Decoded) of
                Decoded -> Meta;
                Visible -> iolist_to_binary(json:encode(Visible, fun json:encode_value/2))
            end;
        _NotAnObject ->
            Meta
    catch
        _:_ -> Meta
    end;
visible_meta(Meta) ->
    Meta.

-spec is_own_key(term()) -> boolean().
is_own_key(<<"_shigoto", _/binary>>) -> true;
is_own_key(Key) when is_atom(Key) -> is_own_key(atom_to_binary(Key));
is_own_key(_Key) -> false.

%% Failing closed: if Shigoto cannot say, the arguments are treated as sensitive.
-spec encryption_enabled() -> boolean().
encryption_enabled() ->
    try
        shigoto_crypto:is_enabled()
    catch
        _:_ -> true
    end.

-spec hidden(map(), binary()) -> map().
hidden(Job, Label) ->
    Errors = [
        (put_back(Error))#{~"attempt" => attempt(Error), ~"error" => ?REDACTED}
     || Error <- errors(Job)
    ],
    Job#{args => Label, meta => Label, errors => Errors}.

%% Whether the entry is a job put back and for how long is not job data, and
%% is what tells it from a failed attempt.
-spec put_back(term()) -> map().
put_back(#{~"snoozed" := Seconds}) -> #{~"snoozed" => Seconds};
put_back(#{snoozed := Seconds}) -> #{~"snoozed" => Seconds};
put_back(_Error) -> #{}.

-spec masked(map(), [binary()]) -> map().
masked(Job, Keys) ->
    Pattern = pattern(Keys),
    Errors = [masked_error(Error, Pattern) || Error <- errors(Job)],
    Fields =
        #{
            Field => document(Value, Keys, Pattern)
         || Field := Value <- maps:with([args, meta], Job)
        },
    maps:merge(Job, Fields#{errors => Errors}).

%% args and meta arrive as a JSON document (binary) or an already decoded map.
-spec document(term(), [binary()], pattern()) -> term().
document(Value, Keys, Pattern) when is_map(Value) ->
    values(Value, Keys, Pattern);
document(Value, Keys, Pattern) when is_binary(Value) ->
    try json:decode(Value) of
        Decoded ->
            iolist_to_binary(json:encode(values(Decoded, Keys, Pattern), fun json:encode_value/2))
    catch
        _:_ -> ?REDACTED
    end;
document(Value, _Keys, _Pattern) ->
    Value.

-spec values(term(), [binary()], pattern()) -> term().
values(Map, Keys, Pattern) when is_map(Map) ->
    #{Key => entry(Key, Value, Keys, Pattern) || Key := Value <- Map};
values(List, Keys, Pattern) when is_list(List) ->
    [values(Value, Keys, Pattern) || Value <- List];
values(Text, _Keys, Pattern) when is_binary(Text) ->
    text(Text, Pattern);
values(Other, _Keys, _Pattern) ->
    Other.

-spec entry(term(), term(), [binary()], pattern()) -> term().
entry(Key, Value, Keys, Pattern) ->
    case sensitive(Key, Keys) of
        true -> ?REDACTED;
        false -> values(Value, Keys, Pattern)
    end.

-spec sensitive(term(), [binary()]) -> boolean().
sensitive(Key, Keys) when is_binary(Key) ->
    Name = ascii_lowercase(Key),
    [Fragment || Fragment <- Keys, binary:match(Name, Fragment) =/= nomatch] =/= [];
sensitive(Key, Keys) when is_atom(Key) ->
    sensitive(atom_to_binary(Key), Keys);
sensitive(_Key, _Keys) ->
    false.

-spec masked_error(term(), pattern()) -> map().
masked_error(Error, Pattern) when is_map(Error) ->
    maps:merge(
        maps:without([error, attempt], Error),
        #{~"attempt" => attempt(Error), ~"error" => text(error_text(Error), Pattern)}
    );
masked_error(Error, Pattern) ->
    #{~"attempt" => ~"?", ~"error" => text(printed(Error), Pattern)}.

-spec attempt(term()) -> term().
attempt(Error) when is_map(Error) ->
    maps:get(~"attempt", Error, maps:get(attempt, Error, ~"?"));
attempt(_Error) ->
    ~"?".

-spec error_text(map()) -> binary().
error_text(Error) ->
    printed(maps:get(~"error", Error, maps:get(error, Error, ~"unknown"))).

-spec printed(term()) -> binary().
printed(Text) when is_binary(Text) -> Text;
printed(Term) -> iolist_to_binary(io_lib:format(~"~0p", [Term])).

-spec errors(map()) -> [term()].
errors(Job) ->
    case maps:get(errors, Job, []) of
        Errors when is_list(Errors) ->
            Errors;
        Errors when is_binary(Errors) ->
            try json:decode(Errors) of
                Decoded when is_list(Decoded) -> Decoded;
                _ -> []
            catch
                _:_ -> []
            end;
        _ ->
            []
    end.

%% Free text: credentials in an authorization header, then `name <op> value`
%% for every sensitive name, in JSON, Erlang term and query-string notation.
-spec text(binary(), pattern()) -> binary().
text(Text, none) ->
    Text;
text(Text, {Scheme, Named, Paired}) ->
    try
        Step1 = replace(Text, Scheme, ~"\\1 [redacted]"),
        Step2 = replace(Step1, Named, ~"\\1[redacted]"),
        replace(Step2, Paired, ~"\\1[redacted]")
    catch
        _:_ -> ?REDACTED
    end.

-spec replace(binary(), re:mp(), binary()) -> binary().
replace(Text, Pattern, Replacement) ->
    case re:replace(Text, Pattern, Replacement, [global, {return, binary}]) of
        Replaced when is_binary(Replaced) -> Replaced
    end.

-spec pattern([binary()]) -> pattern().
pattern([]) ->
    none;
pattern(Keys) ->
    <<"|", Names/binary>> = <<<<"|", (escape(Key))/binary>> || Key <- Keys>>,
    Name = <<"(?:", Names/binary, ")[A-Za-z0-9_.-]*">>,
    Quoted = ~"<<\"(?:[^\"\\\\]|\\\\.)*\">>|\"(?:[^\"\\\\]|\\\\.)*\"",
    Value = <<Quoted/binary, "|<<[^>]*>>|'[^']*'|[^\\s,;&}\\])]+">>,
    {
        compiled(~"(?i)\\b(bearer|basic)\\s+[A-Za-z0-9._~+/=-]+"),
        compiled(
            <<"(?i)(", Name/binary, "[\\\\\"'>]*\\s*(?:=>|:=|=|:)\\s*)(?:", Value/binary, ")">>
        ),
        compiled(<<"(?i)(", Name/binary, "[\\\\\"'>]*\\s*,\\s*)(?:", Quoted/binary, ")">>)
    }.

-spec compiled(binary()) -> re:mp().
compiled(Regex) ->
    {ok, Pattern} = re:compile(Regex),
    Pattern.

-spec escape(binary()) -> binary().
escape(Key) ->
    <<<<(escape_byte(Byte))/binary>> || <<Byte>> <= Key>>.

-spec escape_byte(byte()) -> binary().
escape_byte(Byte) when Byte >= $a, Byte =< $z; Byte >= $0, Byte =< $9; Byte =:= $_ -> <<Byte>>;
escape_byte(Byte) -> <<"\\x", (binary:encode_hex(<<Byte>>))/binary>>.

-spec ascii_lowercase(binary()) -> binary().
ascii_lowercase(Bin) ->
    <<<<(ascii_lowercase_byte(Byte))>> || <<Byte>> <= Bin>>.

-spec ascii_lowercase_byte(byte()) -> byte().
ascii_lowercase_byte(Byte) when Byte >= $A, Byte =< $Z -> Byte + 32;
ascii_lowercase_byte(Byte) -> Byte.
