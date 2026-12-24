-module(shigoto_board_access).
-moduledoc """
Who may use the board. Its pages show job args and its actions change jobs, so
it refuses every request until the host app sets `{security, {Mod, Fun}}`, a
Nova security callback, or opts out with `{security, open}`.
""".

-export([security/0, refuse/1, same_origin/1]).

-doc "The Nova `security` value for the board's routes.".
-spec security() -> false | fun((cowboy_req:req()) -> term()).
security() ->
    case application:get_env(shigoto_board, security) of
        {ok, open} -> false;
        {ok, {Mod, Fun}} when is_atom(Mod), is_atom(Fun) -> fun Mod:Fun/1;
        _ -> fun ?MODULE:refuse/1
    end.

-doc "Refuses a request because no access check is configured.".
-spec refuse(cowboy_req:req()) -> {false, 403, #{binary() => binary()}, binary()}.
refuse(_Req) ->
    {false, 403, #{~"content-type" => ~"text/plain"},
        ~"shigoto_board has no access check. Set {security, {Mod, Fun}} in its app env, or {security, open} to serve it without one.\n"}.

-doc "False when the browser says the request came from another site.".
-spec same_origin(cowboy_req:req()) -> boolean().
same_origin(Req) ->
    Headers = maps:get(headers, Req, #{}),
    case maps:get(~"sec-fetch-site", Headers, undefined) of
        undefined -> origin_matches_host(Headers);
        ~"same-origin" -> true;
        _ -> false
    end.

origin_matches_host(#{~"origin" := Origin} = Headers) ->
    authority(Origin) =:= maps:get(~"host", Headers, undefined);
origin_matches_host(_Headers) ->
    true.

authority(Origin) ->
    case uri_string:parse(Origin) of
        #{host := Host, port := Port} when is_binary(Host), is_integer(Port) ->
            <<Host/binary, ":", (integer_to_binary(Port))/binary>>;
        #{host := Host} when is_binary(Host) ->
            Host;
        _ ->
            undefined
    end.
