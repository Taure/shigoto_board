-module(shigoto_board_csrf).
-moduledoc """
Cross-site request forgery protection for the board's POST actions.

The board has no session of its own (authentication belongs to the host), so
it uses a double-submit token it issues itself. A request is accepted only when
both checks pass:

1. **Same origin.** If the browser sent `Sec-Fetch-Site`, it must be
   `same-origin`. Otherwise the `Origin` header must be present and either
   name the host and port the request was sent to or be listed in the
   `trusted_origins` application env. The request's host and port are its
   Host header or, on HTTP/2, its `:authority`; both sides are compared as
   host and port, so case and a default port written out or left out do not
   matter. `Origin: null` never matches. A request with neither header is
   refused.
2. **Token.** The `x-csrf-token` request header must equal the
   `shigoto_board_csrf` cookie, compared in constant time. The cookie is
   `HttpOnly`, `SameSite=Strict` and scoped to the board's prefix; the page
   carries the same value in `data-board-csrf` on `<body>`, which the Datastar
   post expression sends back as the header.

`trusted_origins` is only needed when the board is served over plain HTTP
behind a proxy that rewrites the `Host` header, so that the origin the browser
sees differs from the host Nova sees. Browsers send `Sec-Fetch-Site` on HTTPS
and on localhost, where no configuration is needed.
""".

-export([token/1, verify/1]).

-define(COOKIE, ~"shigoto_board_csrf").
-define(HEADER, ~"x-csrf-token").
-define(TOKEN_BYTES, 32).
-define(TOKEN_CHARS, 43).

-type rejection() :: cross_site | origin_mismatch | origin_missing | token_missing | token_mismatch.
-export_type([rejection/0]).

-doc """
The token to render into a page. Reuses the request's cookie when it has a
well-formed one; otherwise issues a new token and sets the cookie on the
returned request, which the controller must hand back to Nova.
""".
-spec token(cowboy_req:req()) -> {binary(), cowboy_req:req()}.
token(Req) ->
    case cookie(Req) of
        {ok, Token} ->
            {Token, Req};
        error ->
            Token = base64:encode(crypto:strong_rand_bytes(?TOKEN_BYTES), #{
                mode => urlsafe, padding => false
            }),
            Opts = #{
                path => cookie_path(),
                http_only => true,
                same_site => strict,
                secure => secure(Req)
            },
            {Token, cowboy_req:set_resp_cookie(?COOKIE, Token, Req, Opts)}
    end.

-doc "Check a state-changing request. See the moduledoc for the rules.".
-spec verify(cowboy_req:req()) -> ok | {error, rejection()}.
verify(Req) ->
    case same_origin(Req) of
        ok -> token_matches(Req);
        {error, _} = Error -> Error
    end.

same_origin(Req) ->
    case header(~"sec-fetch-site", Req) of
        ~"same-origin" -> ok;
        undefined -> known_origin(header(~"origin", Req), Req);
        _ -> {error, cross_site}
    end.

known_origin(undefined, _Req) ->
    {error, origin_missing};
known_origin(Origin, Req) ->
    case
        lists:member(Origin, shigoto_board:trusted_origins()) orelse
            same_authority(origin(Origin), request_authority(Req))
    of
        true -> ok;
        false -> {error, origin_mismatch}
    end.

%% A Host header without a port names the default port of whatever scheme the
%% client used, which a proxy in front may have changed: it matches an origin
%% on the default port of the origin's own scheme.
same_authority({ok, Host, Port, _Default}, {ok, Host, Port}) -> true;
same_authority({ok, Host, Default, Default}, {ok, Host, undefined}) -> true;
same_authority(_Origin, _Request) -> false.

%% `null`, and anything that is not a bare `http` or `https` origin, is no
%% authority and never matches.
-spec origin(binary()) ->
    {ok, binary(), inet:port_number(), inet:port_number()} | error.
origin(<<"http://", Authority/binary>>) -> origin(Authority, 80);
origin(<<"https://", Authority/binary>>) -> origin(Authority, 443);
origin(_) -> error.

origin(Authority, Default) ->
    case authority(Authority) of
        {ok, Host, undefined} -> {ok, Host, Default, Default};
        {ok, Host, Port} -> {ok, Host, Port, Default};
        error -> error
    end.

%% HTTP/2 requests carry no Host header, only the host and port Cowboy parsed
%% from `:authority`. Forwarded headers are not read: a client sets them.
-spec request_authority(cowboy_req:req()) ->
    {ok, binary(), inet:port_number() | undefined} | error.
request_authority(Req) ->
    case header(~"host", Req) of
        undefined ->
            case {maps:get(host, Req, undefined), maps:get(port, Req, undefined)} of
                {Host, Port} when is_binary(Host), Host =/= ~"", is_integer(Port) ->
                    {ok, ascii_lowercase(Host), Port};
                _ ->
                    error
            end;
        Host ->
            authority(Host)
    end.

%% Host and port of `host[:port]` or `[ipv6][:port]`, the host in lower case
%% and an IPv6 address kept in brackets, as Cowboy keeps it.
-spec authority(binary()) -> {ok, binary(), inet:port_number() | undefined} | error.
authority(Authority) ->
    try cow_http_hd:parse_host(Authority) of
        {Host, Port} when Host =/= ~"" -> {ok, ascii_lowercase(Host), Port};
        _ -> error
    catch
        _:_ -> error
    end.

-spec ascii_lowercase(binary()) -> binary().
ascii_lowercase(Bin) ->
    <<<<(ascii_lowercase_byte(Byte))>> || <<Byte>> <= Bin>>.

ascii_lowercase_byte(Byte) when Byte >= $A, Byte =< $Z -> Byte + 32;
ascii_lowercase_byte(Byte) -> Byte.

token_matches(Req) ->
    case {cookie(Req), header(?HEADER, Req)} of
        {{ok, Cookie}, Sent} when is_binary(Sent), byte_size(Sent) =:= ?TOKEN_CHARS ->
            case crypto:hash_equals(Cookie, Sent) of
                true -> ok;
                false -> {error, token_mismatch}
            end;
        {{ok, _Cookie}, undefined} ->
            {error, token_missing};
        {error, _Sent} ->
            {error, token_missing};
        _ ->
            {error, token_mismatch}
    end.

-spec cookie(cowboy_req:req()) -> {ok, binary()} | error.
cookie(Req) ->
    try cowboy_req:parse_cookies(Req) of
        Cookies ->
            case lists:keyfind(?COOKIE, 1, Cookies) of
                {_, Token} when is_binary(Token), byte_size(Token) =:= ?TOKEN_CHARS ->
                    case well_formed(Token) of
                        true -> {ok, Token};
                        false -> error
                    end;
                _ ->
                    error
            end
    catch
        _:_ -> error
    end.

cookie_path() ->
    case shigoto_board:prefix() of
        ~"" -> ~"/";
        Prefix -> Prefix
    end.

well_formed(Token) ->
    <<<<C>> || <<C>> <= Token, token_char(C)>> =:= Token.

token_char(C) ->
    (C >= $a andalso C =< $z) orelse (C >= $A andalso C =< $Z) orelse
        (C >= $0 andalso C =< $9) orelse C =:= $- orelse C =:= $_.

secure(Req) ->
    maps:get(scheme, Req, ~"http") =:= ~"https" orelse
        header(~"x-forwarded-proto", Req) =:= ~"https".

-spec header(binary(), cowboy_req:req()) -> binary() | undefined.
header(Name, Req) ->
    case maps:get(Name, maps:get(headers, Req, #{}), undefined) of
        Value when is_binary(Value) -> Value;
        _ -> undefined
    end.
