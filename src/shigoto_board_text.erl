-module(shigoto_board_text).
-moduledoc """
Bounds on how much of one value the board renders, and joining text.
""".

-export([cut/2, cut_parts/2, shortened/2, joined/2]).

-doc """
`Text` when it is at most `Max` bytes, otherwise its first `Max` bytes followed
by ` ... [N bytes, cut]`, where `N` is the size of `Text`. A cut never falls
inside a UTF-8 character.
""".
-spec cut(binary(), pos_integer()) -> binary().
cut(Text, Max) ->
    {Kept, Marker} = cut_parts(Text, Max),
    <<Kept/binary, Marker/binary>>.

-doc """
What `cut/2` keeps of `Text` and the marker it puts after it, which is empty
when nothing was cut.
""".
-spec cut_parts(binary(), pos_integer()) -> {Kept :: binary(), Marker :: binary()}.
cut_parts(Text, Max) when byte_size(Text) =< Max ->
    {Text, ~""};
cut_parts(Text, Max) ->
    Size = integer_to_binary(byte_size(Text)),
    {whole_characters(binary:part(Text, 0, Max)), <<" ... [", Size/binary, " bytes, cut]">>}.

-doc """
`Text` when it is at most `Max` bytes, otherwise its first `Max` bytes followed
by an ellipsis. For names, where the size does not matter.
""".
-spec shortened(binary(), pos_integer()) -> binary().
shortened(Text, Max) when byte_size(Text) =< Max ->
    Text;
shortened(Text, Max) ->
    <<(whole_characters(binary:part(Text, 0, Max)))/binary, (~"\x{2026}")/binary>>.

-doc "`Parts` with `Separator` between them. The work follows the size of the result.".
-spec joined(binary(), [binary()]) -> binary().
joined(_Separator, []) ->
    ~"";
joined(Separator, [First | Rest]) ->
    iolist_to_binary([First | [[Separator, Part] || Part <- Rest]]).

-spec whole_characters(binary()) -> binary().
whole_characters(Part) ->
    case unicode:characters_to_binary(Part) of
        {incomplete, Whole, _Rest} when is_binary(Whole) -> Whole;
        _ -> Part
    end.
