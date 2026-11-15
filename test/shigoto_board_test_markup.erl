-module(shigoto_board_test_markup).
-moduledoc """
Reads the markup of a page, for tests that ask what is on a page and not how
it is written: which elements there are, with which attributes and which text.

It reads what the board writes: tags with double-quoted attribute values.
Markup of another form is not a tag to it, which `tags/1` lets a test notice by
counting.
""".

-export([tags/1, elements/2, texts/1, texts/2, unescape/1]).

-define(TAG,
    ~"<(/?)([A-Za-z!][A-Za-z0-9]*)((?:\\s+[^\\s=<>\"']+(?:=\"[^\"<>]*\")?)*)\\s*>([^<]*)"
).

-doc "Every tag in order, an opening one with its attributes as they are written.".
-spec tags(iodata()) ->
    [{closing, binary()} | {opening, binary(), [{binary(), binary()}]}].
tags(Html) ->
    [tag(Read) || Read <- read(Html)].

-doc """
The elements called `Name` in order: the attributes of each, and the text
between its opening tag and the next tag, both as a reader of the page sees
them.
""".
-spec elements(iodata(), binary()) -> [{#{binary() => binary()}, binary()}].
elements(Html, Name) ->
    [
        {#{Key => unescape(Value) || {Key, Value} <- attributes(Attributes)}, unescape(Text)}
     || [~"", Found, Attributes, Text] <- read(Html), Found =:= Name
    ].

-doc "The text right after the opening tag of each element called `Name`.".
-spec texts(iodata(), binary()) -> [binary()].
texts(Html, Name) ->
    [Text || {_Attributes, Text} <- elements(Html, Name)].

-doc "Every piece of text on the page, wherever it stands.".
-spec texts(iodata()) -> [binary()].
texts(Html) ->
    [unescape(Text) || [_Closing, _Name, _Attributes, Text] <- read(Html), Text =/= ~""].

-doc "A value or a text with its character references read.".
-spec unescape(binary()) -> binary().
unescape(Value) ->
    unescape(Value, [
        {~"&lt;", ~"<"}, {~"&gt;", ~">"}, {~"&quot;", ~"\""}, {~"&#39;", ~"'"}, {~"&amp;", ~"&"}
    ]).

unescape(Value, []) ->
    Value;
unescape(Value, [{Entity, Char} | Rest]) ->
    unescape(binary:replace(Value, Entity, Char, [global]), Rest).

read(Html) ->
    case re:run(Html, ?TAG, [global, {capture, all_but_first, binary}]) of
        {match, Matches} -> Matches;
        nomatch -> []
    end.

tag([~"/", Name, _Attributes, _Text]) ->
    {closing, Name};
tag([~"", Name, Attributes, _Text]) ->
    {opening, Name, attributes(Attributes)}.

attributes(Raw) ->
    case
        re:run(Raw, ~"\\s+([^\\s=<>\"']+)(?:=\"([^\"<>]*)\")?", [
            global, {capture, all_but_first, binary}
        ])
    of
        {match, Matches} -> [attribute(Match) || Match <- Matches];
        nomatch -> []
    end.

attribute([Name]) -> {Name, ~""};
attribute([Name, Value]) -> {Name, Value}.
