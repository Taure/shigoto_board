-module(shigoto_board_confirm).
-moduledoc """
The second step of an action that is only done when asked twice.

The first request is answered with a question and a confirmation that is
written into the question's button. Only a second request carrying that
confirmation does the work, so no single request can.

## What a confirmation covers

A confirmation is a MAC the board computes with a key that never leaves the
node, over

- the CSRF token of the browser that asked,
- the client the host's auth hook named for the request
  (`shigoto_board_client`), when it named one,
- the jobs it is about: the lowest and the highest id, how many there are, and
  a digest of every id together with the number of runs that job had when the
  question was asked (`jobs/1`), and
- the time it runs out, 60 seconds after the question, and
- a random value of its own, so two questions about the same jobs hand out
  two confirmations.

So it is good for exactly the jobs the question was about, in the state they
were in: a request that finds other jobs between those ids, fewer of them, or
one that has run since, is not confirmed by it.

## Once

`check/2` answers `{confirmed, Scope}` the first time a node sees a
confirmation and `spent` after that. The confirmations a node has seen are
kept in a table until they run out. The table is the node's own: on another
node a repeated confirmation is checked again, and finds that the jobs it
covers are no longer the discarded jobs it was issued for.

## The key

The key is the `confirm_secret` application env when the host set one, and
otherwise 32 random bytes made when the node first needs them. A board served
by several nodes behind one address needs `confirm_secret`, the same on each:
without it a confirmation is refused by every node but the one that issued it,
and the board asks again.
""".

-export([new_table/0, jobs/1, issue/2, issue/3, check/2]).

-type scope() :: #{
    from := pos_integer(),
    through := pos_integer(),
    count := pos_integer(),
    jobs := binary()
}.

-export_type([scope/0]).

-define(SECONDS, 60).
-define(MAC_CHARS, 43).
-define(NONCE_BYTES, 9).
-define(NONCE_CHARS, 12).
-define(SPENT, ?MODULE).

-doc """
Create the table of confirmations this node has seen. The calling process owns
it; `shigoto_board_sup` calls this. Without the table no confirmation is
accepted.
""".
-spec new_table() -> ok.
new_table() ->
    case ets:whereis(?SPENT) of
        undefined ->
            _ = ets:new(?SPENT, [named_table, public, set]),
            ok;
        _Table ->
            ok
    end.

-doc """
What stands for a list of jobs in a confirmation: a digest of each id and the
number of runs the job has had, in the order of their ids.
""".
-spec jobs([{Id :: pos_integer(), Runs :: integer()}]) -> binary().
jobs(Jobs) ->
    Listed = [
        [integer_to_binary(Id), $:, integer_to_binary(Runs), $,]
     || {Id, Runs} <- ordsets:from_list(Jobs)
    ],
    encoded(crypto:hash(sha256, Listed)).

-doc """
The query string that confirms acting on the jobs of `Scope`, for the browser
and the client that sent `Req`.
""".
-spec issue(map(), scope()) -> binary().
issue(Req, Scope) ->
    issue(Req, Scope, erlang:system_time(second) + ?SECONDS).

-doc false.
-spec issue(map(), scope(), pos_integer()) -> binary().
issue(Req, Scope = #{from := From, through := Through, count := Count, jobs := Jobs}, Expires) ->
    Nonce = encoded(crypto:strong_rand_bytes(?NONCE_BYTES)),
    iolist_to_binary([
        ~"confirm=",
        mac(Req, Scope, Nonce, Expires),
        ~"&nonce=",
        Nonce,
        ~"&from=",
        integer_to_binary(From),
        ~"&through=",
        integer_to_binary(Through),
        ~"&count=",
        integer_to_binary(Count),
        ~"&jobs=",
        Jobs,
        ~"&expires=",
        integer_to_binary(Expires)
    ]).

-doc """
What the parsed query string of `Req` confirms:

- `none` when it carries no confirmation;
- `{confirmed, Scope}` when it carries one that was issued to the same browser
  and client, has not run out and has not been seen by this node before;
- `spent` when this node has seen it before;
- `refused` otherwise.
""".
-spec check(map(), [{binary(), binary() | true}]) ->
    none | {confirmed, scope()} | spent | refused.
check(Req, Qs) ->
    case lists:keyfind(~"confirm", 1, Qs) of
        false ->
            none;
        {_, Mac} ->
            case {scope(Qs), lists:keyfind(~"nonce", 1, Qs), number(~"expires", Qs)} of
                {{ok, Scope}, {_, <<Nonce:?NONCE_CHARS/binary>>}, {ok, Expires}} when
                    is_binary(Mac)
                ->
                    checked(Mac, mac(Req, Scope, Nonce, Expires), Scope, Expires);
                _ ->
                    refused
            end
    end.

-spec scope([{binary(), binary() | true}]) -> {ok, scope()} | error.
scope(Qs) ->
    case
        {
            number(~"from", Qs),
            number(~"through", Qs),
            number(~"count", Qs),
            lists:keyfind(~"jobs", 1, Qs)
        }
    of
        {{ok, From}, {ok, Through}, {ok, Count}, {_, <<Jobs:?MAC_CHARS/binary>>}} when
            From =< Through
        ->
            {ok, #{from => From, through => Through, count => Count, jobs => Jobs}};
        _ ->
            error
    end.

-spec checked(binary(), binary(), scope(), pos_integer()) ->
    {confirmed, scope()} | spent | refused.
checked(Given, Expected, Scope, Expires) when byte_size(Given) =:= ?MAC_CHARS ->
    Now = erlang:system_time(second),
    case crypto:hash_equals(Given, Expected) andalso Expires >= Now of
        true -> first_use(Expected, Scope, Expires, Now);
        false -> refused
    end;
checked(_Given, _Expected, _Scope, _Expires) ->
    refused.

%% Only a confirmation whose MAC held gets here, so the table holds at most
%% what the board issued in the last `?SECONDS` seconds.
-spec first_use(binary(), scope(), pos_integer(), integer()) ->
    {confirmed, scope()} | spent | refused.
first_use(Mac, Scope, Expires, Now) ->
    try
        _ = ets:select_delete(?SPENT, [{{'_', '$1'}, [{'<', '$1', Now}], [true]}]),
        ets:insert_new(?SPENT, {Mac, Expires})
    of
        true -> {confirmed, Scope};
        false -> spent
    catch
        error:badarg -> refused
    end.

-spec number(binary(), [{binary(), binary() | true}]) -> {ok, pos_integer()} | error.
number(Name, Qs) ->
    case lists:keyfind(Name, 1, Qs) of
        {_, Digits} when is_binary(Digits), byte_size(Digits) >= 1, byte_size(Digits) =< 18 ->
            case <<<<C>> || <<C>> <= Digits, C >= $0, C =< $9>> of
                Digits ->
                    case binary_to_integer(Digits) of
                        0 -> error;
                        Number -> {ok, Number}
                    end;
                _ ->
                    error
            end;
        _ ->
            error
    end.

-spec mac(map(), scope(), binary(), pos_integer()) -> binary().
mac(Req, #{from := From, through := Through, count := Count, jobs := Jobs}, Nonce, Expires) ->
    Message = [
        ~"redrive-all|",
        csrf_token(Req),
        $|,
        client(Req),
        $|,
        Nonce,
        $|,
        integer_to_binary(From),
        $|,
        integer_to_binary(Through),
        $|,
        integer_to_binary(Count),
        $|,
        Jobs,
        $|,
        integer_to_binary(Expires)
    ],
    encoded(crypto:mac(hmac, sha256, shigoto_board:confirm_secret(), Message)).

%% The peer address is not part of it: behind a proxy it can differ between
%% the two requests of one browser.
-spec client(map()) -> binary().
client(Req) ->
    case shigoto_board_auth:client(Req) of
        {key, Key} -> encoded(crypto:hash(sha256, term_to_binary(Key)));
        _NotNamed -> ~""
    end.

-spec encoded(binary()) -> binary().
encoded(Bytes) ->
    base64:encode(Bytes, #{mode => urlsafe, padding => false}).

-spec csrf_token(map()) -> binary().
csrf_token(Req) ->
    case maps:get(~"x-csrf-token", maps:get(headers, Req, #{}), ~"") of
        Token when is_binary(Token) -> Token;
        _ -> ~""
    end.
