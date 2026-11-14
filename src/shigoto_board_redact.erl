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

- a value Shigoto has encrypted is shown as `[encrypted]`, never as ciphertext;
- while Shigoto has an encryption key configured the host has declared job
  arguments sensitive, so `args` and `meta` are shown as `[encrypted]` and
  error text as `[redacted]` (it is stored unencrypted and can quote the
  decrypted arguments). Only a `{Module, Function}` hook overrides this.

Matching is by name, so it is a safety net, not a guarantee: a secret stored
under an unremarkable key is shown. Use `all` or a hook when that matters.
""".

-export([job/1]).

-define(REDACTED, ~"[redacted]").
-define(ENCRYPTED, ~"[encrypted]").

-doc "The job as the board may show it.".
-spec job(map()) -> map().
job(Job) ->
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

%% Failing closed: if Shigoto cannot say, the arguments are treated as sensitive.
encryption_enabled() ->
    try
        shigoto_crypto:is_enabled()
    catch
        _:_ -> true
    end.

hidden(Job, Label) ->
    Errors = [#{~"attempt" => attempt(Error), ~"error" => ?REDACTED} || Error <- errors(Job)],
    Job#{args => Label, meta => Label, errors => Errors}.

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
document(Value, Keys, Pattern) when is_map(Value) ->
    values(Value, Keys, Pattern);
document(Value, Keys, Pattern) when is_binary(Value) ->
    try json:decode(Value) of
        <<"enc:", _/binary>> ->
            ?ENCRYPTED;
        Decoded ->
            iolist_to_binary(json:encode(values(Decoded, Keys, Pattern)))
    catch
        _:_ -> ?REDACTED
    end;
document(Value, _Keys, _Pattern) ->
    Value.

values(Map, Keys, Pattern) when is_map(Map) ->
    #{Key => entry(Key, Value, Keys, Pattern) || Key := Value <- Map};
values(List, Keys, Pattern) when is_list(List) ->
    [values(Value, Keys, Pattern) || Value <- List];
values(<<"enc:", _/binary>>, _Keys, _Pattern) ->
    ?ENCRYPTED;
values(Text, _Keys, Pattern) when is_binary(Text) ->
    text(Text, Pattern);
values(Other, _Keys, _Pattern) ->
    Other.

entry(Key, Value, Keys, Pattern) ->
    case sensitive(Key, Keys) of
        true -> ?REDACTED;
        false -> values(Value, Keys, Pattern)
    end.

sensitive(Key, Keys) when is_binary(Key) ->
    Name = ascii_lowercase(Key),
    lists:any(fun(Fragment) -> binary:match(Name, Fragment) =/= nomatch end, Keys);
sensitive(Key, Keys) when is_atom(Key) ->
    sensitive(atom_to_binary(Key), Keys);
sensitive(_Key, _Keys) ->
    false.

masked_error(Error, Pattern) when is_map(Error) ->
    maps:merge(
        maps:without([error, attempt], Error),
        #{~"attempt" => attempt(Error), ~"error" => text(error_text(Error), Pattern)}
    );
masked_error(Error, Pattern) ->
    #{~"attempt" => ~"?", ~"error" => text(printed(Error), Pattern)}.

attempt(Error) when is_map(Error) ->
    maps:get(~"attempt", Error, maps:get(attempt, Error, ~"?"));
attempt(_Error) ->
    ~"?".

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
-spec text(binary(), term()) -> binary().
text(Text, none) ->
    Text;
text(Text, {Scheme, Named, Paired}) ->
    try
        Step1 = re:replace(Text, Scheme, ~"\\1 [redacted]", [global, {return, binary}]),
        Step2 = re:replace(Step1, Named, ~"\\1[redacted]", [global, {return, binary}]),
        re:replace(Step2, Paired, ~"\\1[redacted]", [global, {return, binary}])
    catch
        _:_ -> ?REDACTED
    end.

pattern([]) ->
    none;
pattern(Keys) ->
    Name = [~"(?:", lists:join(~"|", [escape(Key) || Key <- Keys]), ~")[A-Za-z0-9_.-]*"],
    Quoted = ~"<<\"(?:[^\"\\\\]|\\\\.)*\">>|\"(?:[^\"\\\\]|\\\\.)*\"",
    Value = [Quoted, ~"|<<[^>]*>>|'[^']*'|[^\\s,;&}\\])]+"],
    {ok, Scheme} = re:compile(~"(?i)\\b(bearer|basic)\\s+[A-Za-z0-9._~+/=-]+"),
    {ok, Named} = re:compile([
        ~"(?i)(", Name, ~"[\\\\\"'>]*\\s*(?:=>|:=|=|:)\\s*)(?:", Value, ~")"
    ]),
    {ok, Paired} = re:compile([~"(?i)(", Name, ~"[\\\\\"'>]*\\s*,\\s*)(?:", Quoted, ~")"]),
    {Scheme, Named, Paired}.

escape(Key) ->
    <<<<(escape_byte(Byte))/binary>> || <<Byte>> <= Key>>.

escape_byte(Byte) when Byte >= $a, Byte =< $z; Byte >= $0, Byte =< $9; Byte =:= $_ -> <<Byte>>;
escape_byte(Byte) -> <<"\\x", (binary:encode_hex(<<Byte>>))/binary>>.

ascii_lowercase(Bin) ->
    <<<<(ascii_lowercase_byte(Byte))>> || <<Byte>> <= Bin>>.

ascii_lowercase_byte(Byte) when Byte >= $A, Byte =< $Z -> Byte + 32;
ascii_lowercase_byte(Byte) -> Byte.
