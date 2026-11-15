-module(shigoto_board).

-moduledoc """
Configuration of the board, read from the `shigoto_board` application env.

An option that is not set takes its default. One that is set to a value the
board cannot use is refused when the application starts and when Nova builds
the board's routes (`check_options/0`), so a mistake in `sys.config` stops the
node from starting instead of quietly running with a default. The functions
that read an option still answer its default for an unusable value: the env
can be changed while the node runs.
""".

-export([
    check_options/0,
    prefix/0,
    refresh_ms/0,
    max_streams/0,
    max_streams_per_client/0,
    max_page/0,
    stream_lifetime_ms/0,
    auth/0,
    auth/1,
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
    | {auth_none_in_production, Environment :: term()}
    | {invalid_auth, term()}
    | {auth_callback_not_exported, {module(), atom(), [1 | 2, ...]}}.

-type option_error() :: {invalid_option, Option :: atom(), Expected :: binary()}.

-export_type([auth/0, auth_error/0, option_error/0]).

-define(OPTIONS, [
    prefix,
    refresh_ms,
    max_streams,
    max_streams_per_client,
    max_page,
    stream_lifetime_ms,
    redact,
    redrive_all_max,
    confirm_secret,
    trusted_origins
]).
-define(MAX_PAGE, 100000).
-define(MAX_REDRIVE_ALL, 1000).
-define(SECRET_BYTES, 32).

-doc """
Whether every option that is set can be used. The error names the first one
that cannot and says what it takes, not what it was set to: an option can
hold a secret. `auth` is checked by `auth/0`.
""".
-spec check_options() -> ok | {error, option_error()}.
check_options() ->
    first_unusable(?OPTIONS).

-spec first_unusable([atom()]) -> ok | {error, option_error()}.
first_unusable([Option | Options]) ->
    case application:get_env(shigoto_board, Option) of
        undefined ->
            first_unusable(Options);
        {ok, Value} ->
            case is_usable(Option, Value) of
                true -> first_unusable(Options);
                false -> {error, {invalid_option, Option, expected(Option)}}
            end
    end;
first_unusable([]) ->
    ok.

-spec is_usable(atom(), term()) -> boolean().
is_usable(prefix, Prefix) when is_binary(Prefix) ->
    is_prefix(Prefix);
is_usable(prefix, Prefix) when is_list(Prefix) ->
    [C || C <- Prefix, not (is_integer(C) andalso C >= 0 andalso C =< 255)] =:= [] andalso
        is_prefix(to_bin(Prefix));
is_usable(refresh_ms, Value) ->
    is_integer(Value) andalso Value > 0;
is_usable(max_streams, Value) ->
    is_integer(Value) andalso Value >= 0;
is_usable(max_streams_per_client, Value) ->
    is_integer(Value) andalso Value >= 0;
is_usable(max_page, Value) ->
    is_integer(Value) andalso Value >= 1 andalso Value =< ?MAX_PAGE;
is_usable(stream_lifetime_ms, Value) ->
    is_integer(Value) andalso Value > 0;
is_usable(redact, all) ->
    true;
is_usable(redact, {Module, Function}) when is_atom(Module), is_atom(Function) ->
    code:ensure_loaded(Module) =:= {module, Module} andalso
        erlang:function_exported(Module, Function, 1);
is_usable(redact, Names) when is_list(Names) ->
    [Name || Name <- Names, not (is_atom(Name) orelse (is_binary(Name) andalso Name =/= ~""))] =:=
        [];
is_usable(redrive_all_max, Value) ->
    is_integer(Value) andalso Value >= 1 andalso Value =< ?MAX_REDRIVE_ALL;
is_usable(confirm_secret, Secret) ->
    is_binary(Secret) andalso byte_size(Secret) >= ?SECRET_BYTES;
is_usable(trusted_origins, Origins) when is_list(Origins) ->
    [Origin || Origin <- Origins, not is_origin(Origin)] =:= [];
is_usable(_Option, _Value) ->
    false.

-spec expected(atom()) -> binary().
expected(prefix) ->
    ~"a binary or a string that is empty, or starts with / and does not end with /";
expected(refresh_ms) ->
    ~"an integer above 0";
expected(max_streams) ->
    ~"an integer of 0 or more";
expected(max_streams_per_client) ->
    ~"an integer of 0 or more";
expected(max_page) ->
    ~"an integer from 1 to 100000";
expected(stream_lifetime_ms) ->
    ~"an integer above 0";
expected(redact) ->
    ~"a list of atoms or binaries, the atom all, or {Module, Function} exported with one argument";
expected(redrive_all_max) ->
    ~"an integer from 1 to 1000";
expected(confirm_secret) ->
    ~"a binary of at least 32 bytes";
expected(trusted_origins) ->
    ~"a list of binaries, each an origin as a browser sends it, such as <<\"https://ops.example.com\">>";
expected(_Option) ->
    ~"a value the board can use".

-spec is_prefix(binary()) -> boolean().
is_prefix(~"") ->
    true;
is_prefix(<<$/, _/binary>> = Prefix) ->
    binary:last(Prefix) =/= $/ andalso <<<<C>> || <<C>> <= Prefix, C > $\s, C =/= 127>> =:= Prefix;
is_prefix(_Prefix) ->
    false.

%% An origin is compared with the `Origin` header byte for byte, so it is
%% the scheme and the host in lower case, with the port when it is not the
%% scheme's own, and nothing after that.
-spec is_origin(term()) -> boolean().
is_origin(<<"https://", Host/binary>>) -> is_host(Host);
is_origin(<<"http://", Host/binary>>) -> is_host(Host);
is_origin(_Origin) -> false.

-spec is_host(binary()) -> boolean().
is_host(Host) ->
    Host =/= ~"" andalso
        <<
            <<C>>
         || <<C>> <= Host,
            (C >= $a andalso C =< $z) orelse (C >= $0 andalso C =< $9) orelse C =:= $. orelse
                C =:= $- orelse C =:= $: orelse C =:= $[ orelse C =:= $]
        >> =:= Host.

-doc """
The path the board is mounted under, without a trailing `/`. Default
`/shigoto`.
""".
-spec prefix() -> binary().
prefix() ->
    to_bin(application:get_env(shigoto_board, prefix, ~"/shigoto")).

-doc "How often a live stream sends its page again, in milliseconds. Default 2000.".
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
        N when is_integer(N), N >= 1, N =< ?MAX_PAGE -> N;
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
  It is not accepted in production, see `auth/1`.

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
                false -> {error, {auth_callback_not_exported, {Module, Function, [1, 2]}}}
            end;
        {ok, Other} ->
            {error, {invalid_auth, Other}};
        undefined ->
            {error, auth_not_configured}
    end.

-doc """
`auth/0` for a node whose Nova environment (`{nova, [{environment, _}]}`,
what `nova:get_environment/0` answers and a router is handed) is
`Environment`.

`none` is an error when that is `prod` or `production`, as an atom or as
text and whatever the case: the board then refuses to start and to build its
routes. A board that something in front of it protects in production says so
with a hook that answers `true`.
""".
-spec auth(Environment :: term()) -> {ok, auth()} | {error, auth_error()}.
auth(Environment) ->
    case auth() of
        {ok, none} ->
            case is_production(Environment) of
                true -> {error, {auth_none_in_production, Environment}};
                false -> {ok, none}
            end;
        Other ->
            Other
    end.

-spec is_production(term()) -> boolean().
is_production(Environment) when is_atom(Environment) ->
    is_production(atom_to_binary(Environment));
is_production(Environment) when is_binary(Environment), byte_size(Environment) =< 10 ->
    lists:member(string:lowercase(Environment), [~"prod", ~"production"]);
is_production(Environment) when is_list(Environment), length(Environment) =< 10 ->
    is_production(<<<<C>> || C <- Environment, is_integer(C), C >= 0, C < 128>>);
is_production(_Environment) ->
    false.

-doc """
How many discarded jobs one confirmed "Redrive all" puts back, newest first.
Default 100, at most 1000.
""".
-spec redrive_all_max() -> pos_integer().
redrive_all_max() ->
    case application:get_env(shigoto_board, redrive_all_max, 100) of
        N when is_integer(N), N >= 1, N =< ?MAX_REDRIVE_ALL -> N;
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
        {ok, Secret} when is_binary(Secret), byte_size(Secret) >= ?SECRET_BYTES ->
            Secret;
        _ ->
            case persistent_term:get(?CONFIRM_SECRET, undefined) of
                Secret when is_binary(Secret) ->
                    Secret;
                _ ->
                    Secret = crypto:strong_rand_bytes(?SECRET_BYTES),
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
