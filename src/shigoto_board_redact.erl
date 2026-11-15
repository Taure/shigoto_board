-module(shigoto_board_redact).
-moduledoc """
Decides what of a job's `args`, `meta`, tags and error text the board shows.

Job arguments routinely carry credentials and personal data, and error text is
the printed crash reason, which can repeat them. Everyone who can open the
board would see them, so `job/1` is applied to every job before it is rendered.
What it does follows the `redact` application env:

- a list of key names (default `password`, `passwd`, `pwd`, `passphrase`,
  `secret`, `token`, `jwt`, `authorization`, `credential`, `cookie`,
  `session`, `signature`, `private`, `key`, `otp`, `cvv`, `ssn`, `iban`): in
  `args` and `meta` the value of every key whose name contains one of them, at
  any depth and whatever the case, becomes `[redacted]`. String values, tags
  and error text are scanned for the same names followed by `=`, `:`, `=>` or
  `:=` and a value, and for `Bearer`/`Basic` credentials. `[]` turns masking
  off.
- `all`: `args`, `meta`, tags and error text are never shown.
- `{Module, Function}`: `Module:Function(Job)` returns the job to show and
  nothing else is masked. If it fails, nothing is shown.

Independently of that setting:

- the `meta` keys Shigoto keeps for itself, those that start with `_shigoto`
  (`_shigoto_deps`, `_shigoto_carrier`), are not shown, also not by a hook;
- a value Shigoto has encrypted is shown as `[encrypted]`, never as
  ciphertext, also when a hook returns it;
- while Shigoto has an encryption key configured the host has declared job
  arguments sensitive, so `args` and `meta` are shown as `[encrypted]` and
  tags and error text as `[redacted]` (they are stored unencrypted, and an
  error can quote the decrypted arguments). Only a `{Module, Function}` hook
  overrides this.

Matching is by name, so it is a safety net, not a guarantee: a secret stored
under an unremarkable key is shown. Use `all` or a hook when that matters.

A name matches as a part of a key, so the default `ssn` also masks
`processName` and `otp` masks `footprint`. That errs on the side of masking;
set your own list when it hides too much.

Whoever decided what is shown, a string in `args` or `meta` is cut to 2048
bytes, a key or a tag to 256, and marked ` ... [N bytes, cut]`;
`m:shigoto_board_html` cuts error text the same way where it writes it.
Of a job's tags the first 256 are kept and the job says how many more there
are under `more_tags`, so a job costs what its shown tags cost, however many
it has.
Masking reads a value once from start to end, so its cost follows the size of
the value.
""".

-export([job/1]).

-type names() :: none | {binary:cp(), [binary()]}.

-define(REDACTED, ~"[redacted]").
-define(ENCRYPTED, ~"[encrypted]").
-define(SCHEMES, [~"bearer", ~"basic"]).
-define(VALUE_BYTES, 2048).
-define(KEY_BYTES, 256).
-define(MAX_TAGS, 256).
-define(QUOTE_RUN, 8).
-define(SPACE_RUN, 32).

-define(IS_NAME(C),
    ((C >= $a andalso C =< $z) orelse (C >= $A andalso C =< $Z) orelse
        (C >= $0 andalso C =< $9) orelse C =:= $_ orelse C =:= $. orelse C =:= $-)
).
-define(IS_SPACE(C), (C =:= $\s orelse (C >= $\t andalso C =< $\r))).
-define(IS_QUOTE(C), (C =:= $\\ orelse C =:= $" orelse C =:= $' orelse C =:= $>)).
-define(ENDS_BARE(C),
    (?IS_SPACE(C) orelse C =:= $, orelse C =:= $; orelse C =:= $& orelse C =:= $} orelse
        C =:= $] orelse C =:= $))
).
-define(IS_CREDENTIAL(C),
    ((C >= $a andalso C =< $z) orelse (C >= $A andalso C =< $Z) orelse
        (C >= $0 andalso C =< $9) orelse C =:= $. orelse C =:= $_ orelse C =:= $~ orelse
        C =:= $+ orelse C =:= $/ orelse C =:= $= orelse C =:= $-)
).

-doc "The job as the board may show it.".
-spec job(map()) -> map().
job(Job) ->
    bounded(without_own_keys(without_frames(redacted(Job)))).

-spec redacted(map()) -> map().
redacted(Job) ->
    case shigoto_board:redact() of
        {callback, {Module, Function}} ->
            try Module:Function(Job) of
                Shown when is_map(Shown) -> few_tags(Shown);
                _ -> hidden(Job, ?REDACTED)
            catch
                _:_ -> hidden(Job, ?REDACTED)
            end;
        all ->
            hidden(Job, ?REDACTED);
        {keys, Keys} ->
            case encryption_enabled() of
                true -> hidden(Job, ?ENCRYPTED);
                false -> masked(few_tags(Job), Keys)
            end
    end.

%% Only the first `?MAX_TAGS` tags are read from here on. `more_tags` is the
%% board's own key: whatever a row or a hook put there is dropped.
-spec few_tags(map()) -> map().
few_tags(Job0) ->
    Job = maps:remove(more_tags, Job0),
    case tag_list(maps:get(tags, Job, [])) of
        Tags when is_list(Tags), length(Tags) > ?MAX_TAGS ->
            Job#{tags => lists:sublist(Tags, ?MAX_TAGS), more_tags => length(Tags) - ?MAX_TAGS};
        _ ->
            Job
    end.

%% Tags arrive as a list or as the JSON text of one.
-spec tag_list(term()) -> term().
tag_list(Tags) when is_binary(Tags) ->
    try
        json:decode(Tags)
    catch
        _:_ -> Tags
    end;
tag_list(Tags) ->
    Tags.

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
hidden(Job0, Label) ->
    Job = maps:remove(more_tags, Job0),
    Errors = [
        (put_back(Error))#{~"attempt" => attempt(Error), ~"error" => ?REDACTED}
     || Error <- errors(Job)
    ],
    hidden_tags(Job#{args => Label, meta => Label, errors => Errors}).

%% Tags are stored as they were given, whatever is encrypted.
-spec hidden_tags(map()) -> map().
hidden_tags(#{tags := Tags} = Job) when Tags =/= [], Tags =/= ~"[]" ->
    Job#{tags := [?REDACTED]};
hidden_tags(Job) ->
    Job.

%% Whether the entry is a job put back and for how long is not job data, and
%% is what tells it from a failed attempt.
-spec put_back(term()) -> map().
put_back(#{~"snoozed" := Seconds}) -> #{~"snoozed" => Seconds};
put_back(#{snoozed := Seconds}) -> #{~"snoozed" => Seconds};
put_back(_Error) -> #{}.

-spec masked(map(), [binary()]) -> map().
masked(Job, Keys) ->
    Pattern = names(Keys),
    Errors = [masked_error(Error, Pattern) || Error <- errors(Job)],
    Fields =
        #{
            Field => document(Value, Keys, Pattern)
         || Field := Value <- maps:with([args, meta], Job)
        },
    Tags = #{tags => masked_tags(Value, Pattern) || tags := Value <- maps:with([tags], Job)},
    maps:merge(Job, maps:merge(Fields, Tags#{errors => Errors})).

%% Tags arrive as a list or as the JSON text of one.
-spec masked_tags(term(), names()) -> term().
masked_tags(Tags, Pattern) when is_list(Tags) ->
    [masked_tag(Tag, Pattern) || Tag <- Tags];
masked_tags(Tags, Pattern) when is_binary(Tags) ->
    try json:decode(Tags) of
        Decoded when is_list(Decoded) -> masked_tags(Decoded, Pattern);
        _NotAList -> text(Tags, Pattern)
    catch
        _:_ -> text(Tags, Pattern)
    end;
masked_tags(Tags, _Pattern) ->
    Tags.

-spec masked_tag(term(), names()) -> term().
masked_tag(Tag, Pattern) when is_binary(Tag) -> text(Tag, Pattern);
masked_tag(Tag, _Pattern) -> Tag.

%% args and meta arrive as a JSON document (binary) or an already decoded map.
-spec document(term(), [binary()], names()) -> term().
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

-spec values(term(), [binary()], names()) -> term().
values(Map, Keys, Pattern) when is_map(Map) ->
    #{Key => entry(Key, Value, Keys, Pattern) || Key := Value <- Map};
values(List, Keys, Pattern) when is_list(List) ->
    [values(Value, Keys, Pattern) || Value <- List];
values(Text, _Keys, Pattern) when is_binary(Text) ->
    text(Text, Pattern);
values(Other, _Keys, _Pattern) ->
    Other.

-spec entry(term(), term(), [binary()], names()) -> term().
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

-spec masked_error(term(), names()) -> map().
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

%% Free text: credentials in an authorization header, and `name <op> value`
%% for every sensitive name, in JSON, Erlang term and query-string notation.
%%
%% One pass, forwards. `binary:matches/2` finds where a name or a scheme
%% starts; from each such place the text is read on to the end of the value,
%% and what was read is never read again, so the work is linear in the size of
%% the text whatever it holds:
%%
%% - a value is taken by its first bytes (`<<`, `"`, `'`, or a bare word) and
%%   runs to its closing delimiter, or to the end of the text when there is
%%   none;
%% - where no value follows, the rest of the name is skipped, since any name
%%   inside it would be followed by the same text;
%% - the quotes and the spaces between a name, its operator and its value are
%%   read a bounded number of bytes ahead.
-spec text(binary(), names()) -> binary().
text(Text, none) ->
    Text;
text(Text, {Starts, Keys}) ->
    try
        Lower = ascii_lowercase(Text),
        case binary:matches(Lower, Starts) of
            [] -> Text;
            Found -> iolist_to_binary(masked_text(Found, Text, Lower, Keys, 0, 0, []))
        end
    catch
        _:_ -> ?REDACTED
    end.

-spec masked_text(
    [{non_neg_integer(), non_neg_integer()}],
    binary(),
    binary(),
    [binary()],
    non_neg_integer(),
    non_neg_integer(),
    iolist()
) -> iolist().
masked_text([], Text, _Lower, _Keys, Written, _From, Shown) ->
    [Shown, after_position(Text, Written)];
masked_text([{Start, _Size} | Found], Text, Lower, Keys, Written, From, Shown) when Start < From ->
    masked_text(Found, Text, Lower, Keys, Written, From, Shown);
masked_text([{Start, Size} | Found], Text, Lower, Keys, Written, From, Shown) ->
    case found(binary:part(Lower, Start, Size), Keys, Text, Start, Start + Size) of
        {masked, Kept, Mask, End} ->
            More = [Shown, binary:part(Text, Written, Kept - Written), Mask],
            masked_text(Found, Text, Lower, Keys, End, End, More);
        {nothing, Until} when Until > From ->
            masked_text(Found, Text, Lower, Keys, Written, Until, Shown);
        {nothing, _Until} ->
            masked_text(Found, Text, Lower, Keys, Written, From, Shown)
    end.

-type found() ::
    {masked, Kept :: non_neg_integer(), Mask :: binary(), End :: non_neg_integer()}
    | {nothing, Until :: non_neg_integer()}.

-spec found(binary(), [binary()], binary(), non_neg_integer(), non_neg_integer()) -> found().
found(Word, Keys, Text, Start, End) ->
    Named =
        case lists:member(Word, Keys) of
            true -> named(Text, End);
            false -> {nothing, Start}
        end,
    case {Named, lists:member(Word, ?SCHEMES)} of
        {{nothing, _Until}, true} -> scheme(Text, Start, End, Named);
        _ -> Named
    end.

%% `Name <quotes> <op> Value`, from the end of the part of the name that matched.
-spec named(binary(), non_neg_integer()) -> found().
named(Text, MatchEnd) ->
    NameEnd = MatchEnd + name_run(after_position(Text, MatchEnd), 0),
    QuotesEnd = NameEnd + quote_run(after_position(Text, NameEnd), 0),
    OperatorAt = QuotesEnd + space_run(after_position(Text, QuotesEnd), 0),
    case operator(after_position(Text, OperatorAt)) of
        {Kind, Width} ->
            ValueAt = OperatorAt + Width + space_run(after_position(Text, OperatorAt + Width), 0),
            case value(Kind, after_position(Text, ValueAt)) of
                {Size, Mask} -> {masked, ValueAt, Mask, ValueAt + Size};
                none -> {nothing, NameEnd}
            end;
        none ->
            {nothing, NameEnd}
    end.

%% `Bearer <credential>` and `Basic <credential>`, as a word of their own.
-spec scheme(binary(), non_neg_integer(), non_neg_integer(), found()) -> found().
scheme(Text, Start, End, Otherwise) ->
    case starts_a_word(Text, Start) andalso credential(after_position(Text, End)) of
        Size when is_integer(Size) ->
            {masked, End, <<" ", (?REDACTED)/binary>>, End + Size};
        _ ->
            Otherwise
    end.

-spec starts_a_word(binary(), non_neg_integer()) -> boolean().
starts_a_word(_Text, 0) ->
    true;
starts_a_word(Text, Start) ->
    case binary:at(Text, Start - 1) of
        C when ?IS_NAME(C), C =/= $., C =/= $- -> false;
        _ -> true
    end.

%% Size of the spaces and the credential after a scheme, when both are there.
-spec credential(binary()) -> pos_integer() | none.
credential(Rest) ->
    Spaces = space_run(Rest, 0),
    case Spaces > 0 andalso credential_run(after_position(Rest, Spaces), 0) of
        Size when is_integer(Size), Size > 0 -> Spaces + Size;
        _ -> none
    end.

-spec operator(binary()) -> {assigned | listed, 1..2} | none.
operator(<<$=, $>, _/binary>>) -> {assigned, 2};
operator(<<$:, $=, _/binary>>) -> {assigned, 2};
operator(<<$=, _/binary>>) -> {assigned, 1};
operator(<<$:, _/binary>>) -> {assigned, 1};
operator(<<$,, _/binary>>) -> {listed, 1};
operator(_) -> none.

%% After `,` only a quoted string is a value: `{password,"..."}` is, the
%% second word of `{invalid_token,expired}` is not.
-spec value(assigned | listed, binary()) -> {pos_integer(), binary()} | none.
value(_Kind, <<$<, $<, $", Rest/binary>>) ->
    Quoted = 3 + quoted(Rest, 0),
    {Quoted + binary_end(after_position(Rest, Quoted - 3), 0), ?REDACTED};
value(_Kind, <<$", Rest/binary>>) ->
    {1 + quoted(Rest, 0), ?REDACTED};
value(assigned, <<$<, $<, Rest/binary>>) ->
    {2 + binary_end(Rest, 0), ?REDACTED};
value(assigned, <<$', Rest/binary>>) ->
    {1 + single_quoted(Rest, 0), ?REDACTED};
value(assigned, Rest) ->
    case bare_run(Rest, 0) of
        0 ->
            none;
        Size ->
            Word = ascii_lowercase(binary:part(Rest, 0, Size)),
            case lists:member(Word, ?SCHEMES) andalso credential(after_position(Rest, Size)) of
                More when is_integer(More) ->
                    {Size + More, <<(?REDACTED)/binary, " ", (?REDACTED)/binary>>};
                _ ->
                    {Size, ?REDACTED}
            end
    end;
value(listed, _Rest) ->
    none.

-spec after_position(binary(), non_neg_integer()) -> binary().
after_position(Text, Position) when Position >= byte_size(Text) -> <<>>;
after_position(Text, Position) -> binary:part(Text, Position, byte_size(Text) - Position).

-spec name_run(binary(), non_neg_integer()) -> non_neg_integer().
name_run(<<C, Rest/binary>>, Size) when ?IS_NAME(C) -> name_run(Rest, Size + 1);
name_run(_Rest, Size) -> Size.

-spec quote_run(binary(), non_neg_integer()) -> non_neg_integer().
quote_run(<<C, Rest/binary>>, Size) when ?IS_QUOTE(C), Size < ?QUOTE_RUN ->
    quote_run(Rest, Size + 1);
quote_run(_Rest, Size) ->
    Size.

-spec space_run(binary(), non_neg_integer()) -> non_neg_integer().
space_run(<<C, Rest/binary>>, Size) when ?IS_SPACE(C), Size < ?SPACE_RUN ->
    space_run(Rest, Size + 1);
space_run(_Rest, Size) ->
    Size.

-spec credential_run(binary(), non_neg_integer()) -> non_neg_integer().
credential_run(<<C, Rest/binary>>, Size) when ?IS_CREDENTIAL(C) -> credential_run(Rest, Size + 1);
credential_run(_Rest, Size) -> Size.

-spec bare_run(binary(), non_neg_integer()) -> non_neg_integer().
bare_run(<<C, _/binary>>, Size) when ?ENDS_BARE(C) -> Size;
bare_run(<<_, Rest/binary>>, Size) -> bare_run(Rest, Size + 1);
bare_run(<<>>, Size) -> Size.

%% Up to and with the closing quote; `\` takes the byte after it along.
-spec quoted(binary(), non_neg_integer()) -> non_neg_integer().
quoted(<<$\\, _, Rest/binary>>, Size) -> quoted(Rest, Size + 2);
quoted(<<$", _/binary>>, Size) -> Size + 1;
quoted(<<_, Rest/binary>>, Size) -> quoted(Rest, Size + 1);
quoted(<<>>, Size) -> Size.

-spec single_quoted(binary(), non_neg_integer()) -> non_neg_integer().
single_quoted(<<$', _/binary>>, Size) -> Size + 1;
single_quoted(<<_, Rest/binary>>, Size) -> single_quoted(Rest, Size + 1);
single_quoted(<<>>, Size) -> Size.

-spec binary_end(binary(), non_neg_integer()) -> non_neg_integer().
binary_end(<<$>, $>, _/binary>>, Size) -> Size + 2;
binary_end(<<_, Rest/binary>>, Size) -> binary_end(Rest, Size + 1);
binary_end(<<>>, Size) -> Size.

-spec names([binary()]) -> names().
names([]) -> none;
names(Keys) -> {binary:compile_pattern(Keys ++ ?SCHEMES), Keys}.

%% A page shows a bounded part of any one value, whoever decided what is shown.
-spec bounded(map()) -> map().
bounded(Job) ->
    Tags = #{tags => bounded_tags(Value) || tags := Value <- maps:with([tags], Job)},
    maps:merge(
        maps:merge(Job, Tags),
        #{Field => bounded_document(Value) || Field := Value <- maps:with([args, meta], Job)}
    ).

-spec bounded_tags(term()) -> term().
bounded_tags(Tags) when is_list(Tags) -> [bounded_key(Tag) || Tag <- Tags];
bounded_tags(Tags) -> Tags.

-spec bounded_document(term()) -> term().
bounded_document(Text) when is_binary(Text) ->
    try json:decode(Text) of
        Decoded ->
            case bounded_value(Decoded) of
                Decoded -> Text;
                Cut -> iolist_to_binary(json:encode(Cut, fun json:encode_value/2))
            end
    catch
        _:_ -> shigoto_board_text:cut(Text, ?VALUE_BYTES)
    end;
bounded_document(Value) ->
    bounded_value(Value).

-spec bounded_value(term()) -> term().
bounded_value(Map) when is_map(Map) ->
    #{bounded_key(Key) => bounded_value(Value) || Key := Value <- Map};
bounded_value(List) when is_list(List) ->
    [bounded_value(Value) || Value <- List];
bounded_value(Text) when is_binary(Text) ->
    shigoto_board_text:cut(Text, ?VALUE_BYTES);
bounded_value(Other) ->
    Other.

-spec bounded_key(term()) -> term().
bounded_key(Key) when is_binary(Key) -> shigoto_board_text:cut(Key, ?KEY_BYTES);
bounded_key(Key) -> Key.

-spec ascii_lowercase(binary()) -> binary().
ascii_lowercase(Bin) ->
    <<<<(ascii_lowercase_byte(Byte))>> || <<Byte>> <= Bin>>.

-spec ascii_lowercase_byte(byte()) -> byte().
ascii_lowercase_byte(Byte) when Byte >= $A, Byte =< $Z -> Byte + 32;
ascii_lowercase_byte(Byte) -> Byte.
