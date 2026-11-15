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
host's auth callback runs again: a revoked session loses its live view within
one lifetime. A stream asks for its next frame when the one it has is written,
so a client that reads slowly holds one frame and skips the ticks it missed.
""".

-export([register/0, stream/1, handle_stream/3]).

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

handle_stream({stream, Code, Headers, Poller}, _Callback, Req0) ->
    Deadline = erlang:monotonic_time(millisecond) + shigoto_board:stream_lifetime_ms(),
    Monitor = erlang:monitor(process, Poller),
    Req = cowboy_req:stream_reply(Code, Headers, Req0),
    hold(Req, Monitor, Deadline).

-spec hold(cowboy_req:req(), reference(), integer()) -> no_return().
hold(Req, Monitor, Deadline) ->
    case Deadline - erlang:monotonic_time(millisecond) of
        Left when Left > 0 ->
            receive
                {shigoto_board_frame, Frame} ->
                    ok = cowboy_req:stream_body(Frame, nofin, Req),
                    ok = shigoto_board_poller:ack(),
                    hold(Req, Monitor, Deadline);
                {'DOWN', Monitor, process, _Pid, _Reason} ->
                    finish(Req);
                _Other ->
                    hold(Req, Monitor, Deadline)
            after Left ->
                finish(Req)
            end;
        _ ->
            finish(Req)
    end.

%% Ends the response and the request process. Returning to Nova instead would
%% make it reply a second time.
-spec finish(cowboy_req:req()) -> no_return().
finish(Req) ->
    ok = cowboy_req:stream_body(~"", fin, Req),
    exit(normal).

filters(jobs, Req) ->
    shigoto_board_page_controller:filters_from_qs(cowboy_req:parse_qs(Req));
filters(_Page, _Req) ->
    {ok, undefined}.

headers() ->
    maps:from_list(datastar:sse_headers()).
