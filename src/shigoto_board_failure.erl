-module(shigoto_board_failure).
-moduledoc """
What the board keeps of a reason Shigoto gave or raised.

A database error's message and detail can quote the row, and a raised reason
can hold either, so nothing of a reason is logged or shown but what `reason/1`
keeps: an SQLSTATE, the name of an invalid Shigoto setting, the tag of the
reason, or that it is not known.
""".

-export([read/1, reason/1, why/1]).

-type failure() ::
    {sqlstate, binary()} | database | {setting, atom()} | {tag, atom()} | not_running | unknown.

-export_type([failure/0]).

-doc """
What Shigoto's answer to a read came to: the value it read, or why there is
none. An answer that is neither `{ok, _}` nor `{error, _}` is `unknown`.
""".
-spec read(term()) -> {ok, term()} | {failed, failure()}.
read({ok, Value}) -> {ok, Value};
read({error, Reason}) -> {failed, reason(Reason)};
read(_Unexpected) -> {failed, unknown}.

-doc "The part of `Reason` that is safe to log and show.".
-spec reason(term()) -> failure().
reason({pgsql_error, #{code := <<Code:5/binary>>}}) ->
    case <<<<C>> || <<C>> <= Code, (C >= $0 andalso C =< $9) orelse (C >= $A andalso C =< $Z)>> of
        Code -> {sqlstate, Code};
        _NotAnSqlstate -> database
    end;
reason({pgsql_error, Fields}) when is_map(Fields) ->
    database;
reason({shigoto_config, {invalid, Setting, _Value}}) when is_atom(Setting) ->
    {setting, Setting};
reason({shigoto_db, {Failed, _Reason}}) when is_atom(Failed) ->
    {tag, Failed};
reason({shigoto_db, Failed}) when is_atom(Failed) ->
    {tag, Failed};
reason(Reason) when is_atom(Reason) ->
    {tag, Reason};
reason(Reason) when is_tuple(Reason), tuple_size(Reason) > 0 ->
    case element(1, Reason) of
        Tag when is_atom(Tag) -> {tag, Tag};
        _NoTag -> unknown
    end;
reason(_Reason) ->
    unknown.

-doc "`Failure` as the end of a sentence, without the full stop.".
-spec why(failure()) -> iodata().
why({sqlstate, Code}) -> [~"the database refused it (SQLSTATE ", Code, ~")"];
why(database) -> ~"the database refused it";
why({setting, Setting}) -> [~"the Shigoto setting ", atom_to_binary(Setting), ~" is invalid"];
why({tag, Tag}) -> [~"Shigoto answered ", atom_to_binary(Tag)];
why(not_running) -> ~"it is not running on this node";
why(unknown) -> ~"it failed for a reason the board does not know".
