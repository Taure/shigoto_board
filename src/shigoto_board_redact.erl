-module(shigoto_board_redact).
-moduledoc """
Decides what of a job's `args`, `meta`, tags and error text the board shows.

Job arguments routinely carry credentials and personal data, and error text is
the printed crash reason, which can repeat them. Everyone who can open the
board would see them, so `job/1` is applied to every job before it is rendered.
What it does follows the `redact` application env:

- a list of key names (default `password`, `passwd`, `passphrase`, `secret`,
  `token`, `credential`, `authorization`, `cookie`, `session`, `signature`,
  `private`, `apikey`, and the short names `key`, `pwd`, `pass`, `pin`, `jwt`,
  `otp`, `ssn`, `cvv`, `iban`): in `args` and `meta` the value of every key
  that one of them matches, at any depth and whatever the case, becomes
  `[redacted]`. String values, tags and error text are scanned for the same
  names followed by `=`, `:`, `=>` or `:=` and a value, for `Bearer`/`Basic`
  credentials, and for the user part of a URL (`scheme://user:secret@host`).
  `[]` turns masking off.
- `all`: `args`, `meta`, tags and error text are never shown.
- `{Module, Function}`: `Module:Function(Job)` returns the job to show and
  nothing else is masked. If it fails, nothing is shown.

## Which keys a name matches

A name of four letters or fewer matches a whole word of a key, or that word
with an `s` after it; a longer name matches anywhere in it. Words are what
stands between `_`, `-`, `.`, digits and any other byte that is not a letter,
and a change of case starts a new word (`accessToken` is `access` and `token`,
`HTTPAuth` is `http` and `auth`). A name with anything but letters in it
matches anywhere.

| Key | Shown or masked | Why |
| --- | --- | --- |
| `className`, `processName`, `keyword`, `monkey`, `footprint`, `bypass`, `shipping` | shown | no word of the key is `ssn`, `key`, `otp`, `pass` or `pin` |
| `ssn`, `SSN`, `user_ssn`, `userSsn`, `pwd`, `db_pwd`, `otp`, `cvv`, `iban`, `customerIban` | masked | a whole word is a short name |
| `key`, `api_key`, `apiKey`, `x-api-key`, `unique_key`, `api_keys`, `pin`, `pass` | masked | a whole word is `key`, `pin` or `pass` |
| `apikey`, `accessToken`, `clientsecret`, `password_hash` | masked | a longer name is part of the key |
| `max_tokens`, `sessions_count` | masked | `token` and `session` are longer names, and match anywhere |

In text a name is read with the letters, digits, `_`, `.` and `-` around it,
and that whole word is matched as a key is: `turkey=5` is shown and
`api_key=...` is not.

Matching is by name, so it is a safety net, not a guarantee: a secret stored
under an unremarkable key is shown. Use `all` or a hook when that matters, and
set your own list when the default hides too much.

## What is never shown

Independently of that setting:

- the `meta` keys Shigoto keeps for itself, those that start with `_shigoto`
  (`_shigoto_deps`, `_shigoto_carrier`), are not shown, also not by a hook;
- a value Shigoto has encrypted is shown as `[encrypted]`, never as
  ciphertext, also when a hook returns it;
- while Shigoto has an encryption key configured the host has declared job
  arguments sensitive, so `args` and `meta` are shown as `[encrypted]` and
  tags and error text as `[redacted]` (they are stored unencrypted, and an
  error can quote the decrypted arguments). Only a `{Module, Function}` hook
  overrides this;
- the same goes for a job whose `args`, `meta` or result is stored encrypted,
  on a node that has no key: the node that serves the board need not be one
  that runs jobs, and what tells an encrypted job is the row.

## How much of a value is read

Whoever decided what is shown, the board reads a bounded part of a job, so a
job costs what its shown part costs, however large it is:

- an `args` or `meta` document, and tags or errors that arrive as JSON text,
  of more than 262144 bytes is not read and is shown as
  `[N bytes, not shown]`;
- a string in `args` or `meta` and an error text are cut to 2048 bytes, a key
  or a tag to 256, and marked ` ... [N bytes, cut]`; keys that are the same
  text after the cut are told apart by ` #2`, ` #3`;
- of a job's tags the first 256 are kept and the job says how many more there
  are under `more_tags`.

A value is cut first and masked after that, in one pass from start to end. A
secret the cut falls inside of is masked as a whole: a value that does not
end before the cut is taken to run up to it.
""".

-export([job/1]).

-type names() ::
    none
    | {
        Starts :: binary:cp(),
        Names :: [binary()],
        Anywhere :: binary:cp() | none,
        Words :: [binary()]
    }.
-type mode() :: hook | names().
-type ends() :: whole | cut.

-define(REDACTED, ~"[redacted]").
-define(ENCRYPTED, ~"[encrypted]").
-define(SCHEMES, [~"bearer", ~"basic"]).
-define(AUTHORITY, ~"://").
-define(DOCUMENT_BYTES, 262144).
-define(VALUE_BYTES, 2048).
-define(KEY_BYTES, 256).
-define(MAX_TAGS, 256).
-define(WORD_LETTERS, 4).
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
-define(ENDS_AUTHORITY(C),
    (C =< $\s orelse C =:= $/ orelse C =:= $? orelse C =:= $# orelse C =:= $" orelse
        C =:= $' orelse C =:= $< orelse C =:= $> orelse C =:= $` orelse C =:= $\\)
).
-define(IS_CREDENTIAL(C),
    ((C >= $a andalso C =< $z) orelse (C >= $A andalso C =< $Z) orelse
        (C >= $0 andalso C =< $9) orelse C =:= $. orelse C =:= $_ orelse C =:= $~ orelse
        C =:= $+ orelse C =:= $/ orelse C =:= $= orelse C =:= $-)
).

-doc "The job as the board may show it.".
-spec job(map()) -> map().
job(Job) ->
    case shigoto_board:redact() of
        {callback, {Module, Function}} ->
            try Module:Function(Job) of
                Shown when is_map(Shown) -> shown(Shown, hook);
                _ -> hidden(Job, ?REDACTED)
            catch
                _:_ -> hidden(Job, ?REDACTED)
            end;
        all ->
            hidden(Job, ?REDACTED);
        {keys, Keys} ->
            case encryption_enabled() orelse is_encrypted(Job) of
                true -> hidden(Job, ?ENCRYPTED);
                false -> shown(Job, names(Keys))
            end
    end.

%% `more_tags` is the board's own key: whatever a row or a hook put there is
%% dropped. A hook decides whether a job has `errors`; without a hook it has.
-spec shown(map(), mode()) -> map().
shown(Job0, Mode) ->
    Job = maps:remove(more_tags, Job0),
    Documents =
        #{
            Field => document(Field, Value, Mode)
         || Field := Value <- maps:with([args, meta], Job)
        },
    Errors =
        case Mode =/= hook orelse is_map_key(errors, Job) of
            true -> #{errors => [shown_error(Error, Mode) || Error <- errors(Job)]};
            false -> #{}
        end,
    maps:merge(maps:merge(Job, Documents), maps:merge(shown_tags(Job, Mode), Errors)).

%% Failing closed: if Shigoto cannot say, the arguments are treated as sensitive.
-spec encryption_enabled() -> boolean().
encryption_enabled() ->
    try
        shigoto_crypto:is_enabled()
    catch
        _:_ -> true
    end.

%% Shigoto encrypts `args`, `meta` and a result as a whole, and the row says
%% so to a node that has no key to open it with.
-spec is_encrypted(map()) -> boolean().
is_encrypted(Job) ->
    [] =/= [Field || Field := Value <- maps:with([args, meta, result], Job), is_frame(Value)].

-spec is_frame(term()) -> boolean().
is_frame(<<"enc:", _/binary>>) -> true;
is_frame(<<"\"enc:", _/binary>>) -> true;
is_frame(_Value) -> false.

-spec hidden(map(), binary()) -> map().
hidden(Job0, Label) ->
    Job = maps:remove(more_tags, Job0),
    Errors = [
        (put_back(Error))#{~"attempt" => attempt(Error), ~"error" => ?REDACTED}
     || Error <- errors(Job)
    ],
    Results = #{Field => Label || Field := _ <- maps:with([result, deps_results], Job)},
    hidden_tags(maps:merge(Job#{args => Label, meta => Label, errors => Errors}, Results)).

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

%% Tags arrive as a list or as the JSON text of one. Only the first
%% `?MAX_TAGS` are read.
-spec shown_tags(map(), mode()) -> map().
shown_tags(#{tags := Tags}, Mode) ->
    case tags(Tags, Mode) of
        {Shown, 0} -> #{tags => Shown};
        {Shown, More} -> #{tags => Shown, more_tags => More}
    end;
shown_tags(_Job, _Mode) ->
    #{}.

-spec tags(term(), mode()) -> {term(), non_neg_integer()}.
tags(Tags, _Mode) when is_binary(Tags), byte_size(Tags) > ?DOCUMENT_BYTES ->
    {[not_shown(byte_size(Tags))], 0};
tags(Tags, Mode) when is_binary(Tags) ->
    try json:decode(Tags) of
        Decoded when is_list(Decoded) -> tags(Decoded, Mode);
        _NotAList -> {text(Tags, ?VALUE_BYTES, Mode), 0}
    catch
        _:_ -> {text(Tags, ?VALUE_BYTES, Mode), 0}
    end;
tags(Tags, Mode) when is_list(Tags), length(Tags) > ?MAX_TAGS ->
    {[tag(Tag, Mode) || Tag <- lists:sublist(Tags, ?MAX_TAGS)], length(Tags) - ?MAX_TAGS};
tags(Tags, Mode) when is_list(Tags) ->
    {[tag(Tag, Mode) || Tag <- Tags], 0};
tags(Tags, _Mode) ->
    {Tags, 0}.

-spec tag(term(), mode()) -> term().
tag(Tag, Mode) when is_binary(Tag) -> text(Tag, ?KEY_BYTES, Mode);
tag(Tag, _Mode) -> Tag.

%% args and meta arrive as a JSON document (binary) or an already decoded
%% map. A document is decoded once, and what was text is text again when it
%% is shown: the text it was when nothing in it changed.
-spec document(args | meta, term(), mode()) -> term().
document(_Field, Text, _Mode) when is_binary(Text), byte_size(Text) > ?DOCUMENT_BYTES ->
    not_shown(byte_size(Text));
document(_Field, <<"enc:", _/binary>>, _Mode) ->
    ?ENCRYPTED;
document(Field, Text, Mode) when is_binary(Text) ->
    try json:decode(Text) of
        Decoded ->
            case value(without_own_keys(Field, Decoded), Mode) of
                Decoded -> Text;
                ?ENCRYPTED -> ?ENCRYPTED;
                Shown -> iolist_to_binary(json:encode(Shown, fun json:encode_value/2))
            end
    catch
        _:_ -> unreadable(Text, Mode)
    end;
document(Field, Value, Mode) ->
    case erlang:external_size(Value) > ?DOCUMENT_BYTES of
        true -> not_shown(erlang:external_size(Value));
        false -> value(without_own_keys(Field, Value), Mode)
    end.

%% Text that is not JSON has no keys to go by. A hook has decided to show it.
-spec unreadable(binary(), mode()) -> binary().
unreadable(Text, hook) -> text(Text, ?VALUE_BYTES, hook);
unreadable(_Text, _Names) -> ?REDACTED.

-spec not_shown(non_neg_integer()) -> binary().
not_shown(Bytes) ->
    <<"[", (integer_to_binary(Bytes))/binary, " bytes, not shown]">>.

%% Shigoto keeps what it needs itself in `meta`, under keys that start with
%% `_shigoto`: the ids a job waits for, the context a propagator carries.
-spec without_own_keys(args | meta, term()) -> term().
without_own_keys(meta, Meta) when is_map(Meta) ->
    #{Key => Value || Key := Value <- Meta, not is_own_key(Key)};
without_own_keys(_Field, Value) ->
    Value.

-spec is_own_key(term()) -> boolean().
is_own_key(<<"_shigoto", _/binary>>) -> true;
is_own_key(Key) when is_atom(Key) -> is_own_key(atom_to_binary(Key));
is_own_key(_Key) -> false.

%% A frame is ciphertext whoever decided what is shown, at any depth.
-spec value(term(), mode()) -> term().
value(Map, Mode) when is_map(Map) ->
    Entries = [
        {shown_key(Key), entry(Key, Value, Mode)}
     || Key := Value <- maps:iterator(Map, ordered)
    ],
    Shown = maps:from_list(Entries),
    case map_size(Shown) =:= map_size(Map) of
        true -> Shown;
        false -> maps:from_list(numbered(Entries, #{}))
    end;
value(List, Mode) when is_list(List) ->
    [value(Value, Mode) || Value <- List];
value(<<"enc:", _/binary>>, _Mode) ->
    ?ENCRYPTED;
value(Text, Mode) when is_binary(Text) ->
    text(Text, ?VALUE_BYTES, Mode);
value(Other, _Mode) ->
    Other.

-spec entry(term(), term(), mode()) -> term().
entry(Key, Value, Mode) ->
    case sensitive(Key, Mode) of
        true -> ?REDACTED;
        false -> value(Value, Mode)
    end.

%% Keys that differ after the cut are the same text when they are shown. The
%% second and later ones say which they are, so no value goes missing.
-spec numbered([{term(), term()}], #{term() => pos_integer()}) -> [{term(), term()}].
numbered([{Key, Value} | Rest], Seen) ->
    case Seen of
        #{Key := Times} when is_binary(Key) ->
            Numbered = <<Key/binary, " #", (integer_to_binary(Times + 1))/binary>>,
            [{Numbered, Value} | numbered(Rest, Seen#{Key := Times + 1})];
        #{} ->
            [{Key, Value} | numbered(Rest, Seen#{Key => 1})]
    end;
numbered([], _Seen) ->
    [].

-spec shown_key(term()) -> term().
shown_key(Key) when is_binary(Key) -> shigoto_board_text:cut(Key, ?KEY_BYTES);
shown_key(Key) -> Key.

-spec sensitive(term(), mode()) -> boolean().
sensitive(Key, {_Starts, _Names, Anywhere, Words}) when is_binary(Key) ->
    (Anywhere =/= none andalso binary:match(ascii_lowercase(Key), Anywhere) =/= nomatch) orelse
        (Words =/= [] andalso has_word(words(Key), Words));
sensitive(Key, Mode) when is_atom(Key) ->
    sensitive(atom_to_binary(Key), Mode);
sensitive(_Key, _Mode) ->
    false.

-spec has_word([binary()], [binary()]) -> boolean().
has_word([Word | Rest], Names) ->
    lists:member(Word, Names) orelse lists:member(singular(Word), Names) orelse
        has_word(Rest, Names);
has_word([], _Names) ->
    false.

-spec singular(binary()) -> binary().
singular(Word) ->
    case byte_size(Word) > 1 andalso binary:last(Word) of
        $s -> binary:part(Word, 0, byte_size(Word) - 1);
        _ -> Word
    end.

%% The words of a name, in lower case. A word ends at anything that is not a
%% letter, where a capital follows a small letter, and before the last capital
%% of a run of capitals that a small letter follows.
-spec words(binary()) -> [binary()].
words(Name) ->
    words(Name, ascii_lowercase(Name), 0, none, 0).

%% `Start` is where the word being read starts, and `Capitals` how many
%% capitals it ends in so far.
-spec words(binary(), binary(), non_neg_integer(), non_neg_integer() | none, non_neg_integer()) ->
    [binary()].
words(<<C, Rest/binary>>, Lower, At, none, _Capitals) when C >= $a, C =< $z ->
    words(Rest, Lower, At + 1, At, 0);
words(<<C, Rest/binary>>, Lower, At, Start, Capitals) when
    C >= $a, C =< $z, Capitals >= 2, is_integer(Start)
->
    [word(Lower, Start, At - 1) | words(Rest, Lower, At + 1, At - 1, 0)];
words(<<C, Rest/binary>>, Lower, At, Start, _Capitals) when C >= $a, C =< $z ->
    words(Rest, Lower, At + 1, Start, 0);
words(<<C, Rest/binary>>, Lower, At, none, _Capitals) when C >= $A, C =< $Z ->
    words(Rest, Lower, At + 1, At, 1);
words(<<C, Rest/binary>>, Lower, At, Start, 0) when C >= $A, C =< $Z, is_integer(Start) ->
    [word(Lower, Start, At) | words(Rest, Lower, At + 1, At, 1)];
words(<<C, Rest/binary>>, Lower, At, Start, Capitals) when C >= $A, C =< $Z ->
    words(Rest, Lower, At + 1, Start, Capitals + 1);
words(<<_, Rest/binary>>, Lower, At, none, _Capitals) ->
    words(Rest, Lower, At + 1, none, 0);
words(<<_, Rest/binary>>, Lower, At, Start, _Capitals) when is_integer(Start) ->
    [word(Lower, Start, At) | words(Rest, Lower, At + 1, none, 0)];
words(<<>>, _Lower, _At, none, _Capitals) ->
    [];
words(<<>>, Lower, At, Start, _Capitals) when is_integer(Start) ->
    [word(Lower, Start, At)].

-spec word(binary(), non_neg_integer(), non_neg_integer()) -> binary().
word(Lower, Start, End) ->
    binary:part(Lower, Start, End - Start).

-spec shown_error(term(), mode()) -> map().
shown_error(Error, Mode) when is_map(Error) ->
    maps:merge(
        maps:without([error, attempt], Error),
        #{~"attempt" => attempt(Error), ~"error" => text(error_text(Error), ?VALUE_BYTES, Mode)}
    );
shown_error(Error, Mode) ->
    #{~"attempt" => ~"?", ~"error" => text(printed(Error), ?VALUE_BYTES, Mode)}.

-spec attempt(term()) -> term().
attempt(Error) when is_map(Error) ->
    maps:get(~"attempt", Error, maps:get(attempt, Error, ~"?"));
attempt(_Error) ->
    ~"?".

-spec error_text(map()) -> binary().
error_text(Error) ->
    printed(maps:get(~"error", Error, maps:get(error, Error, ~"unknown"))).

-spec printed(term()) -> binary().
printed(Text) when is_binary(Text) ->
    Text;
printed(Term) ->
    iolist_to_binary(io_lib:format(~"~0p", [Term], [{chars_limit, 2 * ?VALUE_BYTES}])).

-spec errors(map()) -> [term()].
errors(Job) ->
    case maps:get(errors, Job, []) of
        Errors when is_list(Errors) ->
            Errors;
        Errors when is_binary(Errors), byte_size(Errors) > ?DOCUMENT_BYTES ->
            [not_shown(byte_size(Errors))];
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

%% Free text. At most `Limit` bytes of it are read: it is cut first, and what
%% is kept is masked.
-spec text(binary(), pos_integer(), mode()) -> binary().
text(Text, Limit, Mode) ->
    case shigoto_board_text:cut_parts(Text, Limit) of
        {Kept, ~""} -> scanned(Kept, whole, Mode);
        {Kept, Marker} -> <<(scanned(Kept, cut, Mode))/binary, Marker/binary>>
    end.

%% Credentials in an authorization header, the user part of a URL, and
%% `name <op> value` for every sensitive name, in JSON, Erlang term and
%% query-string notation.
%%
%% One pass, forwards. `binary:matches/2` finds where a name, a scheme or the
%% `://` of a URL starts; from each such place the text is read on to the end
%% of the value, and what was read is never read again, so the work is linear
%% in the size of the text whatever it holds:
%%
%% - a name is read with the name characters before and after it, and that
%%   whole word is matched as a key is, once;
%% - a value is taken by its first bytes (`<<`, `"`, `\"`, `'`, or a bare word)
%%   and runs to its closing delimiter, or to the end of the text when there
%%   is none, so a value the text was cut inside of is masked as a whole;
%% - where no value follows, the rest of the name is skipped, since any name
%%   inside it would be followed by the same text;
%% - the quotes and the spaces between a name, its operator and its value are
%%   read a bounded number of bytes ahead.
-spec scanned(binary(), ends(), mode()) -> binary().
scanned(Text, Ends, {Starts, _Names, _Anywhere, _Words} = Names) ->
    try
        Lower = ascii_lowercase(Text),
        case binary:matches(Lower, Starts) of
            [] -> Text;
            Found -> iolist_to_binary(masked_text(Found, Text, Lower, {Names, Ends}, 0, 0, []))
        end
    catch
        _:_ -> ?REDACTED
    end;
scanned(Text, _Ends, _Mode) ->
    Text.

-spec masked_text(
    [{non_neg_integer(), non_neg_integer()}],
    binary(),
    binary(),
    {names(), ends()},
    non_neg_integer(),
    non_neg_integer(),
    iolist()
) -> iolist().
masked_text([], Text, _Lower, _Rules, Written, _From, Shown) ->
    [Shown, after_position(Text, Written)];
masked_text([{Start, _Size} | Found], Text, Lower, Rules, Written, From, Shown) when Start < From ->
    masked_text(Found, Text, Lower, Rules, Written, From, Shown);
masked_text([{Start, Size} | Found], Text, Lower, Rules, Written, From, Shown) ->
    case found(binary:part(Lower, Start, Size), Rules, Text, Start, Start + Size) of
        {masked, Kept, Mask, End} ->
            More = [Shown, binary:part(Text, Written, Kept - Written), Mask],
            masked_text(Found, Text, Lower, Rules, End, End, More);
        {nothing, Until} when Until > From ->
            masked_text(Found, Text, Lower, Rules, Written, Until, Shown);
        {nothing, _Until} ->
            masked_text(Found, Text, Lower, Rules, Written, From, Shown)
    end.

-type found() ::
    {masked, Kept :: non_neg_integer(), Mask :: binary(), End :: non_neg_integer()}
    | {nothing, Until :: non_neg_integer()}.

-spec found(binary(), {names(), ends()}, binary(), non_neg_integer(), non_neg_integer()) ->
    found().
found(?AUTHORITY, {_Names, Ends}, Text, _Start, End) ->
    user_part(Text, End, Ends);
found(Word, {{_Starts, Listed, _Anywhere, _Words} = Names, _Ends}, Text, Start, End) ->
    Named =
        case lists:member(Word, Listed) of
            true -> named(Text, Start, End, Names);
            false -> {nothing, Start}
        end,
    case {Named, lists:member(Word, ?SCHEMES)} of
        {{nothing, _Until}, true} -> scheme(Text, Start, End, Named);
        _ -> Named
    end;
found(_Word, _Rules, _Text, Start, _End) ->
    {nothing, Start}.

%% `Name <quotes> <op> Value`, where the name is the whole word around the
%% part of it that matched.
-spec named(binary(), non_neg_integer(), non_neg_integer(), names()) -> found().
named(Text, Start, MatchEnd, Names) ->
    NameStart = Start - name_run_before(Text, Start, 0),
    NameEnd = MatchEnd + name_run(after_position(Text, MatchEnd), 0),
    case is_sensitive_name(Text, NameStart, NameEnd, Names) of
        true -> assigned(Text, NameEnd);
        false -> {nothing, NameEnd}
    end.

%% In printed text a line break is `\n`, and the letter belongs to it, not to
%% the name after it.
-spec is_sensitive_name(binary(), non_neg_integer(), non_neg_integer(), names()) -> boolean().
is_sensitive_name(Text, NameStart, NameEnd, Names) ->
    Name = binary:part(Text, NameStart, NameEnd - NameStart),
    sensitive(Name, Names) orelse
        (NameStart > 0 andalso binary:at(Text, NameStart - 1) =:= $\\ andalso
            sensitive(after_position(Name, 1), Names)).

-spec assigned(binary(), non_neg_integer()) -> found().
assigned(Text, NameEnd) ->
    QuotesEnd = NameEnd + quote_run(after_position(Text, NameEnd), 0),
    OperatorAt = QuotesEnd + space_run(after_position(Text, QuotesEnd), 0),
    case operator(after_position(Text, OperatorAt)) of
        {Kind, Width} ->
            ValueAt = OperatorAt + Width + space_run(after_position(Text, OperatorAt + Width), 0),
            case value_size(Kind, after_position(Text, ValueAt)) of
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

%% The user part of `scheme://user:secret@host`, from after `://`: what
%% follows the first `:` of it, or all of it when it has none. A URL the text
%% was cut inside of, before any `@`, is taken to be inside its user part.
-spec user_part(binary(), non_neg_integer(), ends()) -> found().
user_part(Text, At, Ends) ->
    Rest = after_position(Text, At),
    Size = authority_run(Rest, 0),
    Authority = binary:part(Rest, 0, Size),
    case {binary:matches(Authority, ~"@"), Ends} of
        {[], cut} when Size =:= byte_size(Rest) ->
            user_secret(Authority, At, Size);
        {[], _Ends} ->
            {nothing, At};
        {[Sign | Signs], _Ends} ->
            Last = last_position(Sign, Signs),
            user_secret(binary:part(Authority, 0, Last), At, Last)
    end.

-spec last_position({non_neg_integer(), non_neg_integer()}, [
    {non_neg_integer(), non_neg_integer()}
]) -> non_neg_integer().
last_position({Position, _Size}, []) -> Position;
last_position(_Earlier, [Next | Rest]) -> last_position(Next, Rest).

-spec user_secret(binary(), non_neg_integer(), non_neg_integer()) -> found().
user_secret(UserPart, At, Size) ->
    Secret =
        case binary:match(UserPart, ~":") of
            {Colon, 1} -> Colon + 1;
            nomatch -> 0
        end,
    case Secret < Size of
        true -> {masked, At + Secret, ?REDACTED, At + Size};
        false -> {nothing, At}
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
-spec value_size(assigned | listed, binary()) -> {pos_integer(), binary()} | none.
value_size(Kind, <<$<, $<, Rest/binary>>) ->
    case string_size(Rest) of
        none when Kind =:= assigned -> {2 + binary_end(Rest, 0), ?REDACTED};
        none -> none;
        Size -> {2 + Size + binary_end(after_position(Rest, Size), 0), ?REDACTED}
    end;
value_size(Kind, Rest) ->
    case string_size(Rest) of
        none -> unquoted(Kind, Rest);
        Size -> {Size, ?REDACTED}
    end.

-spec unquoted(assigned | listed, binary()) -> {pos_integer(), binary()} | none.
unquoted(assigned, <<$', Rest/binary>>) ->
    {1 + single_quoted(Rest, 0), ?REDACTED};
unquoted(assigned, Rest) ->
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
unquoted(listed, _Rest) ->
    none.

%% The size of the string `Rest` starts with: `"..."`, or `\"...\"` and so on
%% where the text is a string printed inside a string.
-spec string_size(binary()) -> pos_integer() | none.
string_size(Rest) ->
    Escapes = backslash_run(Rest, 0),
    case after_position(Rest, Escapes) of
        <<$", Inner/binary>> -> Escapes + 1 + quoted(Inner, Escapes, 0, 0);
        _ -> none
    end.

-spec after_position(binary(), non_neg_integer()) -> binary().
after_position(Text, Position) when Position >= byte_size(Text) -> <<>>;
after_position(Text, Position) -> binary:part(Text, Position, byte_size(Text) - Position).

-spec name_run(binary(), non_neg_integer()) -> non_neg_integer().
name_run(<<C, Rest/binary>>, Size) when ?IS_NAME(C) -> name_run(Rest, Size + 1);
name_run(_Rest, Size) -> Size.

%% How many name characters stand right before `Position`.
-spec name_run_before(binary(), non_neg_integer(), non_neg_integer()) -> non_neg_integer().
name_run_before(Text, Position, Size) when Size < Position ->
    case binary:at(Text, Position - Size - 1) of
        C when ?IS_NAME(C) -> name_run_before(Text, Position, Size + 1);
        _ -> Size
    end;
name_run_before(_Text, _Position, Size) ->
    Size.

-spec authority_run(binary(), non_neg_integer()) -> non_neg_integer().
authority_run(<<C, _/binary>>, Size) when ?ENDS_AUTHORITY(C) -> Size;
authority_run(<<_, Rest/binary>>, Size) -> authority_run(Rest, Size + 1);
authority_run(<<>>, Size) -> Size.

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

-spec backslash_run(binary(), non_neg_integer()) -> non_neg_integer().
backslash_run(<<$\\, Rest/binary>>, Size) when Size < ?QUOTE_RUN -> backslash_run(Rest, Size + 1);
backslash_run(_Rest, Size) -> Size.

%% Up to and with the closing quote of a string that was opened by a quote
%% with `Escapes` backslashes before it. Printing a string doubles its
%% backslashes and puts one before each quote, so the quote that closes it is
%% the first one with `Escapes` backslashes before it, give or take whole
%% printed backslashes: with none, an even number.
-spec quoted(binary(), non_neg_integer(), non_neg_integer(), non_neg_integer()) ->
    non_neg_integer().
quoted(<<$\\, Rest/binary>>, Escapes, Run, Size) ->
    quoted(Rest, Escapes, Run + 1, Size + 1);
quoted(<<$", _/binary>>, Escapes, Run, Size) when Run rem (2 * (Escapes + 1)) =:= Escapes ->
    Size + 1;
quoted(<<_, Rest/binary>>, Escapes, _Run, Size) ->
    quoted(Rest, Escapes, 0, Size + 1);
quoted(<<>>, _Escapes, _Run, Size) ->
    Size.

-spec single_quoted(binary(), non_neg_integer()) -> non_neg_integer().
single_quoted(<<$', _/binary>>, Size) -> Size + 1;
single_quoted(<<_, Rest/binary>>, Size) -> single_quoted(Rest, Size + 1);
single_quoted(<<>>, Size) -> Size.

-spec binary_end(binary(), non_neg_integer()) -> non_neg_integer().
binary_end(<<$>, $>, _/binary>>, Size) -> Size + 2;
binary_end(<<_, Rest/binary>>, Size) -> binary_end(Rest, Size + 1);
binary_end(<<>>, Size) -> Size.

-spec names([binary()]) -> names().
names([]) ->
    none;
names(Names) ->
    Anywhere =
        case [Name || Name <- Names, not is_short_word(Name)] of
            [] -> none;
            Long -> binary:compile_pattern(Long)
        end,
    {
        binary:compile_pattern(Names ++ ?SCHEMES ++ [?AUTHORITY]),
        Names,
        Anywhere,
        [Name || Name <- Names, is_short_word(Name)]
    }.

-spec is_short_word(binary()) -> boolean().
is_short_word(Name) ->
    byte_size(Name) =< ?WORD_LETTERS andalso <<<<C>> || <<C>> <= Name, C >= $a, C =< $z>> =:= Name.

-spec ascii_lowercase(binary()) -> binary().
ascii_lowercase(Bin) ->
    <<<<(ascii_lowercase_byte(Byte))>> || <<Byte>> <= Bin>>.

-spec ascii_lowercase_byte(byte()) -> byte().
ascii_lowercase_byte(Byte) when Byte >= $A, Byte =< $Z -> Byte + 32;
ascii_lowercase_byte(Byte) -> Byte.
