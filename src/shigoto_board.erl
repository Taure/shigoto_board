-module(shigoto_board).

-moduledoc """
Configuration of the board, read from the `shigoto_board` application env.
""".

-export([
    prefix/0,
    refresh_ms/0,
    max_streams/0,
    stream_lifetime_ms/0,
    auth/0,
    trusted_origins/0,
    redact/0,
    queue_names/0
]).

-define(REDACT_KEYS, [
    ~"password", ~"passwd", ~"secret", ~"token", ~"authorization", ~"credential", ~"cookie", ~"key"
]).

-type auth() :: none | {module(), atom()}.
-type auth_error() ::
    auth_not_configured
    | {invalid_auth, term()}
    | {auth_callback_not_exported, {module(), atom(), 1}}.

-export_type([auth/0, auth_error/0]).

-spec prefix() -> binary().
prefix() ->
    to_bin(application:get_env(shigoto_board, prefix, ~"/shigoto")).

-spec refresh_ms() -> pos_integer().
refresh_ms() ->
    case application:get_env(shigoto_board, refresh_ms, 2000) of
        N when is_integer(N), N > 0 -> N;
        _ -> 2000
    end.

-doc "How many live streams may be open at once. Default 50.".
-spec max_streams() -> non_neg_integer().
max_streams() ->
    case application:get_env(shigoto_board, max_streams, 50) of
        N when is_integer(N), N >= 0 -> N;
        _ -> 50
    end.

-doc "How long one live stream may stay open before the browser must reconnect. Default 5 minutes.".
-spec stream_lifetime_ms() -> pos_integer().
stream_lifetime_ms() ->
    case application:get_env(shigoto_board, stream_lifetime_ms, 300000) of
        N when is_integer(N), N > 0 -> N;
        _ -> 300000
    end.

-doc """
Who may use the board. There is no default: the host must set `auth` to

- `{Module, Function}`, a Nova security callback `Module:Function(Req)` that is
  put on every board route, or
- `none`, the explicit opt-out for a board that is protected some other way.

Anything else is an error and the router refuses to build its routes.
""".
-spec auth() -> {ok, auth()} | {error, auth_error()}.
auth() ->
    case application:get_env(shigoto_board, auth) of
        {ok, none} ->
            {ok, none};
        {ok, {Module, Function}} when is_atom(Module), is_atom(Function) ->
            case
                code:ensure_loaded(Module) =:= {module, Module} andalso
                    erlang:function_exported(Module, Function, 1)
            of
                true -> {ok, {Module, Function}};
                false -> {error, {auth_callback_not_exported, {Module, Function, 1}}}
            end;
        {ok, Other} ->
            {error, {invalid_auth, Other}};
        undefined ->
            {error, auth_not_configured}
    end.

-doc """
Extra origins (`~"https://ops.example.com"`) whose POST requests are accepted
when the browser sends no `Sec-Fetch-Site` header. Empty by default; see
`m:shigoto_board_csrf`.
""".
-spec trusted_origins() -> [binary()].
trusted_origins() ->
    case application:get_env(shigoto_board, trusted_origins, []) of
        Origins when is_list(Origins) -> [Origin || Origin <- Origins, is_binary(Origin)];
        _ -> []
    end.

-doc """
How job `args`, `meta` and error text are masked before they are shown; see
`m:shigoto_board_redact`. The `redact` env is a list of key names, `all` or
`{Module, Function}`. Anything else is treated as `all`.
""".
-spec redact() -> {keys, [binary()]} | {callback, {module(), atom()}} | all.
redact() ->
    case application:get_env(shigoto_board, redact, ?REDACT_KEYS) of
        Keys when is_list(Keys) ->
            {keys, [Key || Key <- [key_name(Key) || Key <- Keys], Key =/= <<>>]};
        {Module, Function} when is_atom(Module), is_atom(Function) ->
            {callback, {Module, Function}};
        _ ->
            all
    end.

-spec key_name(term()) -> binary().
key_name(Key) when is_atom(Key) -> key_name(atom_to_binary(Key));
key_name(Key) when is_binary(Key) -> <<<<(ascii_lowercase(Byte))>> || <<Byte>> <= Key>>;
key_name(_) -> <<>>.

-spec ascii_lowercase(byte()) -> byte().
ascii_lowercase(Byte) when Byte >= $A, Byte =< $Z -> Byte + 32;
ascii_lowercase(Byte) -> Byte.

-doc "Names of the queues Shigoto is configured to run, regular and fanout.".
-spec queue_names() -> [binary()].
queue_names() ->
    Regular = [Name || {Name, _Concurrency} <- shigoto_config:queues(), is_binary(Name)],
    Fanout = [
        Name
     || {Name, _Concurrency, _Opts} <- shigoto_config:fanout_queues(), is_binary(Name)
    ],
    Regular ++ Fanout.

-spec to_bin(term()) -> binary().
to_bin(V) when is_binary(V) ->
    V;
to_bin(V) when is_list(V) ->
    <<<<C:8>> || C <- V, is_integer(C)>>;
to_bin(_) ->
    ~"/shigoto".
