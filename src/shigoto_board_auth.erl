-module(shigoto_board_auth).
-moduledoc """
What the host's `auth` hook is asked, and how the board reads its answer.

## The hook

`{auth, {Module, Function}}` names a function the board calls before every
request, as the Nova security callback of its routes. It is called as

- `Module:Function(Req, Attempt)` when the module exports it with two
  arguments, where `Attempt` is `view` for a page, a live stream or an asset,
  and `{action, Action}` for a request that changes something. `Action` is one
  of `pause_queue`, `resume_queue`, `retry_job`, `cancel_job`, `redrive_job`
  and `redrive_all`.
- `Module:Function(Req)` otherwise. Such a hook is not told what is attempted,
  so the board takes its yes as a yes to everything: it must let through only
  those who may act.

It answers what a Nova security callback answers: `true` or `{true, AuthData}`
to let the request through, `{false, Status, Headers}` or `{redirect, Path}`
to stop it. Anything else stops the request with 401.

## Read-only

A hook of either arity can let someone look without letting them act: it
answers `{true, AuthData}` where `AuthData` is a map with
`shigoto_board_read_only => true`. For such a request

- pages and live streams are rendered without the action buttons, and
- every action is answered 403, also when the hook let it through.

The marker is the atom `true`. The atom `false`, or no marker, is someone who
may act. Any other value (`~"true"`, `1`, `"yes"`) is a mistake in the hook
that the board cannot read either way, so it refuses the request with 403,
whatever was attempted, and logs `shigoto_board_auth_data_invalid` with the
name of the key.

A hook with two arguments can instead refuse `{action, _}` with
`{false, 403, #{}}`. The buttons are then still shown to someone it lets
`view`, unless it marks them read-only as above.

## Who a stream belongs to

At most `max_streams_per_client` live streams are open per client. A client is
the `shigoto_board_client` of the `AuthData` map when the hook gave one, and
the peer address of the connection otherwise. Behind a reverse proxy every
request has the proxy's address, so everyone shares one client: have the hook
answer `{true, #{shigoto_board_client => UserOrSessionId}}` to count per user.

The name is an atom or a binary of 1 to 255 bytes. Anything else is not used:
the client is then the peer address, and the board logs
`shigoto_board_auth_data_invalid` once.

## A stream that stays open

A live stream is one request that can stay open for `stream_lifetime_ms`. The
hook is asked about it again, as `view` and with the request the stream was
opened with, every 30 seconds and before the first frame after anyone has
acted on the board. The stream ends when the hook no longer lets the request
through, when it raises, and when it now gives the request another role, so
that the browser opens it again as what it has become. With `{auth, none}`
nothing is asked.

## A host override

Nova's `secure` option on the `nova_apps` entry replaces these callbacks with
the host's own. That callback is not told what is attempted either, but its
`{true, AuthData}` is read the same way, so it can still mark a request
read-only. A marker the board cannot read makes such a request read-only.
""".

-include_lib("kernel/include/logger.hrl").

-export([
    view/1,
    pause_queue/1,
    resume_queue/1,
    retry_job/1,
    cancel_job/1,
    redrive_job/1,
    redrive_all/1
]).
-export([role/1, client/1, view_again/1]).
-export([forget_warnings/0]).

-define(CLIENT_BYTES, 255).
-define(WARNED_CLIENT, {?MODULE, warned_client}).

-type action() ::
    pause_queue | resume_queue | retry_job | cancel_job | redrive_job | redrive_all.
-type attempt() :: view | {action, action()}.
-type role() :: operator | viewer.
-type client() :: {key, term()} | {peer, tuple()} | unknown.

-export_type([action/0, attempt/0, role/0, client/0]).

-doc "Security callback of the pages, streams and assets.".
-spec view(map()) -> term().
view(Req) -> asked(Req, view).

-doc "Security callback of `POST <prefix>/queues/:queue/pause`.".
-spec pause_queue(map()) -> term().
pause_queue(Req) -> asked(Req, {action, pause_queue}).

-doc "Security callback of `POST <prefix>/queues/:queue/resume`.".
-spec resume_queue(map()) -> term().
resume_queue(Req) -> asked(Req, {action, resume_queue}).

-doc "Security callback of `POST <prefix>/jobs/:id/retry`.".
-spec retry_job(map()) -> term().
retry_job(Req) -> asked(Req, {action, retry_job}).

-doc "Security callback of `POST <prefix>/jobs/:id/cancel`.".
-spec cancel_job(map()) -> term().
cancel_job(Req) -> asked(Req, {action, cancel_job}).

-doc "Security callback of `POST <prefix>/dlq/:id/redrive`.".
-spec redrive_job(map()) -> term().
redrive_job(Req) -> asked(Req, {action, redrive_job}).

-doc "Security callback of `POST <prefix>/dlq/redrive-all`.".
-spec redrive_all(map()) -> term().
redrive_all(Req) -> asked(Req, {action, redrive_all}).

-doc """
Whether the request may act. `viewer` when the hook marked it read-only,
`operator` otherwise, which includes a board mounted with `{auth, none}`. A
marker that is neither `true` nor `false` is logged and read as `viewer`.
""".
-spec role(map()) -> role().
role(#{auth_data := #{shigoto_board_read_only := true}}) ->
    viewer;
role(#{auth_data := #{shigoto_board_read_only := false}}) ->
    operator;
role(#{auth_data := #{shigoto_board_read_only := _Unreadable}} = Req) ->
    invalid(shigoto_board_read_only, ~"the atom true or the atom false", Req),
    viewer;
role(_Req) ->
    operator.

-doc """
Asks the hook again whether `Req`, the request an open live stream was opened
with, may still view: `{ok, Role}` with the role it has now, `stop` when the
hook refuses it, answers anything else or raises.
""".
-spec view_again(map()) -> {ok, role()} | stop.
view_again(Req0) ->
    Req = maps:remove(auth_data, Req0),
    case shigoto_board:auth() of
        {ok, none} ->
            {ok, role(Req0)};
        {ok, {_Module, _Function}} ->
            try asked(Req, view) of
                true -> {ok, operator};
                {true, AuthData} -> {ok, role(Req#{auth_data => AuthData})};
                _Refused -> stop
            catch
                _:_ -> stop
            end;
        {error, _Reason} ->
            stop
    end.

-doc "Whose live stream the request opens. See the moduledoc.".
-spec client(map()) -> client().
client(#{auth_data := #{shigoto_board_client := Key}} = Req) ->
    case is_client_name(Key) of
        true ->
            {key, Key};
        false ->
            case persistent_term:get(?WARNED_CLIENT, false) of
                true ->
                    ok;
                false ->
                    ok = persistent_term:put(?WARNED_CLIENT, true),
                    invalid(shigoto_board_client, ~"an atom or a binary of 1 to 255 bytes", Req)
            end,
            peer(Req)
    end;
client(Req) ->
    peer(Req).

-doc false.
-spec forget_warnings() -> ok.
forget_warnings() ->
    _ = persistent_term:erase(?WARNED_CLIENT),
    ok.

-spec is_client_name(term()) -> boolean().
is_client_name(Key) when is_atom(Key) -> true;
is_client_name(Key) when is_binary(Key) -> Key =/= ~"" andalso byte_size(Key) =< ?CLIENT_BYTES;
is_client_name(_Key) -> false.

-spec peer(map()) -> client().
peer(#{peer := {Address, _Port}}) when is_tuple(Address) -> {peer, Address};
peer(_Req) -> unknown.

%% The value is not logged: it is what the host keeps about who is asking.
-spec invalid(atom(), binary(), map()) -> ok.
invalid(Key, Expected, Req) ->
    ?LOG_WARNING(#{
        msg => ~"shigoto_board_auth_data_invalid",
        key => Key,
        expected => Expected,
        path => maps:get(path, Req, undefined)
    }),
    ok.

-spec asked(map(), attempt()) -> term().
asked(Req, Attempt) ->
    case shigoto_board:auth() of
        {ok, {Module, Function}} ->
            Answer =
                case erlang:function_exported(Module, Function, 2) of
                    true -> Module:Function(Req, Attempt);
                    false -> Module:Function(Req)
                end,
            answered(Answer, Attempt, Req);
        _ ->
            {false, 403, #{}}
    end.

-spec answered(term(), attempt(), map()) -> term().
answered({true, #{shigoto_board_read_only := true}}, {action, _Action}, _Req) ->
    {false, 403, #{}};
answered({true, #{shigoto_board_read_only := ReadOnly}} = Answer, _Attempt, _Req) when
    is_boolean(ReadOnly)
->
    Answer;
answered({true, #{shigoto_board_read_only := _Unreadable}}, _Attempt, Req) ->
    invalid(shigoto_board_read_only, ~"the atom true or the atom false", Req),
    {false, 403, #{}};
answered(Answer, _Attempt, _Req) ->
    Answer.
