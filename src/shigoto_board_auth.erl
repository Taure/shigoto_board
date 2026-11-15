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

A hook with two arguments can instead refuse `{action, _}` with
`{false, 403, #{}}`. The buttons are then still shown to someone it lets
`view`, unless it marks them read-only as above.

## Who a stream belongs to

At most `max_streams_per_client` live streams are open per client. A client is
the `shigoto_board_client` of the `AuthData` map when the hook gave one, and
the peer address of the connection otherwise. Behind a reverse proxy every
request has the proxy's address, so everyone shares one client: have the hook
answer `{true, #{shigoto_board_client => UserOrSessionId}}` to count per user.

## A host override

Nova's `secure` option on the `nova_apps` entry replaces these callbacks with
the host's own. That callback is not told what is attempted either, but its
`{true, AuthData}` is read the same way, so it can still mark a request
read-only.
""".

-export([
    view/1,
    pause_queue/1,
    resume_queue/1,
    retry_job/1,
    cancel_job/1,
    redrive_job/1,
    redrive_all/1
]).
-export([role/1, client/1]).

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
`operator` otherwise, which includes a board mounted with `{auth, none}`.
""".
-spec role(map()) -> role().
role(#{auth_data := #{shigoto_board_read_only := true}}) -> viewer;
role(_Req) -> operator.

-doc "Whose live stream the request opens. See the moduledoc.".
-spec client(map()) -> client().
client(#{auth_data := #{shigoto_board_client := Key}}) -> {key, Key};
client(#{peer := {Address, _Port}}) when is_tuple(Address) -> {peer, Address};
client(_Req) -> unknown.

-spec asked(map(), attempt()) -> term().
asked(Req, Attempt) ->
    case shigoto_board:auth() of
        {ok, {Module, Function}} ->
            Answer =
                case erlang:function_exported(Module, Function, 2) of
                    true -> Module:Function(Req, Attempt);
                    false -> Module:Function(Req)
                end,
            answered(Answer, Attempt);
        _ ->
            {false, 403, #{}}
    end.

-spec answered(term(), attempt()) -> term().
answered({true, #{shigoto_board_read_only := true}}, {action, _Action}) -> {false, 403, #{}};
answered(Answer, _Attempt) -> Answer.
