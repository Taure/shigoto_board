-module(shigoto_board_sse).
-moduledoc """
The board's live transport: one SSE stream per open page.

`stream/1` is a normal Nova controller. It answers 404 for a page that has no
live region, 400 for a query string the jobs page refuses and 503 when
`max_streams` streams are already open, or `max_streams_per_client` for the
client asking; otherwise it
subscribes to `m:shigoto_board_poller` and returns `{stream, Code, Headers,
Source}`. That tuple is picked up by a return-handler we register
(`handle_stream/3`), which `stream_reply`s the SSE headers and then **holds the
connection**, forwarding the frames the poller sends. It never returns, so
Nova's buffered `render_response` (which would reply again and crash) never
runs. See novaframework/nova#387.

The stream does no rendering of its own. Per-connection state (the jobs
filter/page) rides as query params on the stream URL and becomes the view it
subscribes to, together with the `t:shigoto_board_auth:role/0` of the request,
so viewers of the same slice with the same role share one render.

A stream ends after `stream_lifetime_ms`, whatever the client does. The page
opens it with Datastar's `retry: 'always'`, so the browser reconnects and the
host's auth callback runs again. While it is open the callback is asked about
it again every 30 seconds (`ask_again_ms/0`) and before the first frame after
anyone has acted on the board, and the stream ends when the answer is no
longer the one it was opened with (`shigoto_board_auth:view_again/1`): a
revoked session loses its live view within that time.

A stream asks for its next frame when the one it has is written, so a client
that reads slowly holds one frame and skips the ticks it missed. While a
frame is being written nothing else is looked at, so a client that stops
reading holds its stream until the transport gives up on the write (ranch's
`send_timeout`, 30 seconds by default).
""".

-export([register/0, stream/1, handle_stream/3]).
-export([ask_again_ms/0]).

-define(ASK_AGAIN_MS, 30000).

-type held() :: #{
    monitor := reference(),
    deadline := integer(),
    asked := integer(),
    role := shigoto_board_auth:role()
}.

-define(PAGES, #{
    ~"overview" => overview,
    ~"queues" => queues,
    ~"workers" => workers,
    ~"jobs" => jobs,
    ~"batches" => batches,
    ~"failures" => failures,
    ~"dlq" => dlq
}).

-spec register() -> ok | {error, atom()}.
register() ->
    nova_handlers:register_handler(stream, fun ?MODULE:handle_stream/3).

%% Nova controller: GET <prefix>/sse/:page
-spec stream(map()) ->
    {stream, 200, map(), pid()} | {status, 400 | 404} | {status, 503, map()}.
stream(Req) ->
    Name = maps:get(~"page", maps:get(bindings, Req, #{}), undefined),
    case ?PAGES of
        #{Name := Page} ->
            case filters(Page, Req) of
                {ok, Filters} ->
                    subscribe(
                        {Page, Filters, shigoto_board_auth:role(Req)},
                        shigoto_board_auth:client(Req)
                    );
                {error, _Refused} ->
                    {status, 400}
            end;
        _ ->
            {status, 404}
    end.

subscribe(View, Client) ->
    case shigoto_board_poller:subscribe(View, Client) of
        {ok, Poller} ->
            {stream, 200, headers(), Poller};
        {error, _} ->
            {status, 503, #{~"retry-after" => ~"5"}}
    end.

-spec handle_stream({stream, pos_integer(), map(), pid()}, term(), map()) -> no_return().
handle_stream({stream, Code, Headers, Poller}, _Callback, Req0) ->
    Now = erlang:monotonic_time(millisecond),
    Monitor = erlang:monitor(process, Poller),
    Req = cowboy_req:stream_reply(Code, Headers, Req0),
    hold(Req, #{
        monitor => Monitor,
        deadline => Now + shigoto_board:stream_lifetime_ms(),
        asked => Now,
        role => shigoto_board_auth:role(Req0)
    }).

-doc "How long an open stream goes without the auth hook being asked about it again.".
-spec ask_again_ms() -> pos_integer().
ask_again_ms() ->
    ?ASK_AGAIN_MS.

-spec hold(cowboy_req:req(), held()) -> no_return().
hold(Req, Held = #{monitor := Monitor, deadline := Deadline, asked := Asked}) ->
    Now = erlang:monotonic_time(millisecond),
    case {Deadline - Now, Asked + ?MODULE:ask_again_ms() - Now} of
        {Left, _Due} when Left =< 0 ->
            finish(Req);
        {_Left, Due} when Due =< 0 ->
            hold(Req, asked_again(Req, Held, Now));
        {Left, Due} ->
            receive
                {shigoto_board_frame, Frame} ->
                    ok = cowboy_req:stream_body(Frame, nofin, Req),
                    ok = shigoto_board_poller:ack(),
                    hold(Req, Held);
                shigoto_board_acted ->
                    hold(Req, Held#{asked := Now - ?MODULE:ask_again_ms()});
                {'DOWN', Monitor, process, _Pid, _Reason} ->
                    finish(Req);
                _Other ->
                    hold(Req, Held)
            after min(Left, Due) ->
                hold(Req, Held)
            end
    end.

-spec asked_again(cowboy_req:req(), held(), integer()) -> held().
asked_again(Req, Held = #{role := Role}, Now) ->
    case shigoto_board_auth:view_again(Req) of
        {ok, Role} -> Held#{asked := Now};
        _ -> finish(Req)
    end.

%% Ends the response and the request process. Returning to Nova instead would
%% make it reply a second time.
-spec finish(cowboy_req:req()) -> no_return().
finish(Req) ->
    ok = cowboy_req:stream_body(~"", fin, Req),
    exit(normal).

filters(jobs, Req) ->
    shigoto_board_page_controller:filters_from_request(Req);
filters(_Page, _Req) ->
    {ok, undefined}.

%% A frame is job data: nothing between the board and the browser keeps it.
headers() ->
    (maps:from_list(datastar:sse_headers()))#{~"cache-control" => ~"no-store"}.
