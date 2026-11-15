-module(shigoto_board).

-moduledoc """
Configuration of the board, read from the `shigoto_board` application env.
""".

-export([
    prefix/0,
    refresh_ms/0,
    max_streams/0,
    max_streams_per_client/0,
    max_page/0,
    stream_lifetime_ms/0,
    auth/0,
    redrive_all_max/0,
    confirm_secret/0,
    trusted_origins/0,
    redact/0,
    queue_names/0
]).

-define(CONFIRM_SECRET, {shigoto_board, confirm_secret}).
-define(REDACT_KEYS, [
    ~"password",
    ~"passwd",
    ~"passphrase",
    ~"secret",
    ~"token",
    ~"credential",
    ~"authorization",
    ~"cookie",
    ~"session",
    ~"signature",
    ~"private",
    ~"apikey",
    ~"key",
    ~"pwd",
    ~"pass",
    ~"pin",
    ~"jwt",
    ~"otp",
    ~"ssn",
    ~"cvv",
    ~"iban"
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

-doc """
How many live streams one client may have open at once; see
`shigoto_board_auth:client/1` for what a client is. Default 10.
""".
-spec max_streams_per_client() -> non_neg_integer().
max_streams_per_client() ->
    case application:get_env(shigoto_board, max_streams_per_client, 10) of
        N when is_integer(N), N >= 0 -> N;
        _ -> 10
    end.

-doc """
The last page of the jobs list that can be asked for. A page is read with an
`OFFSET`, so the cost of a view grows with its page number. Default 400, which
is 10000 jobs deep.
""".
-spec max_page() -> pos_integer().
max_page() ->
    case application:get_env(shigoto_board, max_page, 400) of
        N when is_integer(N), N >= 1, N =< 100000 -> N;
        _ -> 400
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

- `{Module, Function}`, a hook the board asks before every request, exported
  as `Module:Function(Req, Attempt)` or `Module:Function(Req)`; see
  `m:shigoto_board_auth` for what it is asked and what it may answer, or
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
                    (erlang:function_exported(Module, Function, 2) orelse
                        erlang:function_exported(Module, Function, 1))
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
How many discarded jobs one confirmed "Redrive all" puts back, newest first.
Default 100, at most 1000.
""".
-spec redrive_all_max() -> pos_integer().
redrive_all_max() ->
    case application:get_env(shigoto_board, redrive_all_max, 100) of
        N when is_integer(N), N >= 1, N =< 1000 -> N;
        _ -> 100
    end.

-doc """
The key confirmations are signed with; see `m:shigoto_board_confirm`. The
`confirm_secret` env when it is a binary of at least 32 bytes, otherwise 32
random bytes kept for as long as the node runs.
""".
-spec confirm_secret() -> binary().
confirm_secret() ->
    case application:get_env(shigoto_board, confirm_secret) of
        {ok, Secret} when is_binary(Secret), byte_size(Secret) >= 32 ->
            Secret;
        _ ->
            case persistent_term:get(?CONFIRM_SECRET, undefined) of
                Secret when is_binary(Secret) ->
                    Secret;
                _ ->
                    Secret = crypto:strong_rand_bytes(32),
                    ok = persistent_term:put(?CONFIRM_SECRET, Secret),
                    Secret
            end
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
How job `args`, `meta`, tags and error text are masked before they are shown; see
`m:shigoto_board_redact`. The `redact` env is a list of key names, `all` or
`{Module, Function}`. Anything else is treated as `all`.
""".
-spec redact() -> {keys, [binary()]} | {callback, {module(), atom()}} | all.
redact() ->
    case application:get_env(shigoto_board, redact, ?REDACT_KEYS) of
        Keys when is_list(Keys) ->
            {keys, [Key || Key <- [key_name(Key) || Key <- Keys], Key =/= ~""]};
        {Module, Function} when is_atom(Module), is_atom(Function) ->
            {callback, {Module, Function}};
        _ ->
            all
    end.

-spec key_name(term()) -> binary().
key_name(Key) when is_atom(Key) -> key_name(atom_to_binary(Key));
key_name(Key) when is_binary(Key) -> <<<<(ascii_lowercase(Byte))>> || <<Byte>> <= Key>>;
key_name(_) -> ~"".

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
