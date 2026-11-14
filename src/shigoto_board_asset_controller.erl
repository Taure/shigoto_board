-module(shigoto_board_asset_controller).
-moduledoc """
Serves the board's own static assets.

The assets are a closed set: each route names exactly one file under the
board's `priv` directory and nothing from the request is used to build a path.
What can be read therefore does not depend on how the host's Nova version
treats `.`, `..` or encoded segments in a request path.
""".

-export([stylesheet/1, script/1]).

-type reply() ::
    {sendfile, 200, map(), {0, non_neg_integer(), file:filename_all()}, binary()}
    | {status, 404}.

-doc "GET <prefix>/assets/css/shigoto_board.css".
-spec stylesheet(map()) -> reply().
stylesheet(_Req) ->
    send("static/assets/css/shigoto_board.css", ~"text/css").

-doc "GET <prefix>/assets/js/datastar.js".
-spec script(map()) -> reply().
script(_Req) ->
    send("static/assets/js/datastar.js", ~"text/javascript").

-spec send(string(), binary()) -> reply().
send(Asset, ContentType) ->
    case code:priv_dir(shigoto_board) of
        {error, bad_name} ->
            {status, 404};
        PrivDir ->
            Path = filename:join(PrivDir, Asset),
            case filelib:file_size(Path) of
                0 ->
                    {status, 404};
                Size ->
                    Headers = #{~"x-content-type-options" => ~"nosniff"},
                    {sendfile, 200, Headers, {0, Size, Path}, ContentType}
            end
    end.
