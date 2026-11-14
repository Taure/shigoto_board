-module(shigoto_board_poller).
-moduledoc """
Renders the live regions once per refresh tick and fans the result out to the
open streams.

A stream subscribes with the view it shows (`{Page, Filters}`). Every
`refresh_ms` the poller renders each distinct view that has at least one
subscriber, once, and sends the frame to all of them, so the work done against
Shigoto's database depends on how many different views are open, not on how
many browsers are connected. The next tick is scheduled when a pass has
finished: a slow database slows the refresh down instead of piling queries up.

At most `max_streams` subscriptions exist at a time; `subscribe/1` refuses the
rest. A subscriber is dropped when its process exits.
""".
-behaviour(gen_server).

-include_lib("kernel/include/logger.hrl").

-export([start_link/0, subscribe/1, stream_count/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-define(SELECTOR, ~"#page").

-type view() :: {Page :: atom(), Filters :: map() | undefined}.
-type state() :: #{
    subscribers := #{pid() => view()},
    timer := reference() | undefined,
    failing := boolean()
}.

-export_type([view/0]).

-spec start_link() -> gen_server:start_ret().
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-doc """
Subscribe the calling process to `View`. It then receives
`{shigoto_board_frame, Frame}` on every tick until it exits. Returns the poller
pid so the caller can monitor it.
""".
-spec subscribe(view()) -> {ok, pid()} | {error, too_many_streams | unavailable}.
subscribe(View) ->
    try
        gen_server:call(?MODULE, {subscribe, View})
    catch
        exit:_ -> {error, unavailable}
    end.

-doc "Number of streams currently subscribed.".
-spec stream_count() -> non_neg_integer().
stream_count() ->
    gen_server:call(?MODULE, stream_count).

-spec init([]) -> {ok, state()}.
init([]) ->
    {ok, #{subscribers => #{}, timer => undefined, failing => false}}.

-spec handle_call(term(), gen_server:from(), state()) -> {reply, term(), state()}.
handle_call({subscribe, View}, {Pid, _Tag}, State = #{subscribers := Subscribers}) ->
    case is_map_key(Pid, Subscribers) orelse map_size(Subscribers) < shigoto_board:max_streams() of
        true ->
            _ = erlang:monitor(process, Pid),
            {reply, {ok, self()}, schedule(State#{subscribers := Subscribers#{Pid => View}})};
        false ->
            {reply, {error, too_many_streams}, State}
    end;
handle_call(stream_count, _From, State = #{subscribers := Subscribers}) ->
    {reply, map_size(Subscribers), State};
handle_call(_Request, _From, State) ->
    {reply, {error, unknown_call}, State}.

-spec handle_cast(term(), state()) -> {noreply, state()}.
handle_cast(_Msg, State) ->
    {noreply, State}.

-spec handle_info(term(), state()) -> {noreply, state()}.
handle_info(tick, State = #{subscribers := Subscribers}) ->
    Views = lists:usort(maps:values(Subscribers)),
    Frames = #{View => frame(View) || View <- Views},
    _ = [
        Pid ! {shigoto_board_frame, Frame}
     || Pid := View <- Subscribers, {ok, Frame} <- [maps:get(View, Frames)]
    ],
    Failed = [View || View := error <- Frames],
    {noreply, schedule(report(Failed, State#{timer := undefined}))};
handle_info({'DOWN', _Ref, process, Pid, _Reason}, State = #{subscribers := Subscribers}) ->
    {noreply, State#{subscribers := maps:remove(Pid, Subscribers)}};
handle_info(_Info, State) ->
    {noreply, State}.

-spec schedule(state()) -> state().
schedule(State = #{subscribers := Subscribers, timer := undefined}) when
    map_size(Subscribers) > 0
->
    State#{timer := erlang:send_after(shigoto_board:refresh_ms(), self(), tick)};
schedule(State) ->
    State.

-spec frame(view()) -> {ok, binary()} | error.
frame({Page, Filters}) ->
    try
        Inner = shigoto_board_page_controller:page_inner(Page, Filters),
        {ok,
            iolist_to_binary(
                datastar:patch_elements(Inner, #{selector => ?SELECTOR, mode => inner})
            )}
    catch
        _:_ -> error
    end.

%% Logged when rendering starts failing, not on every tick while it does.
-spec report([view()], state()) -> state().
report([], State) ->
    State#{failing := false};
report(_Failed, State = #{failing := true}) ->
    State;
report(Failed, State) ->
    ?LOG_WARNING(#{
        msg => ~"shigoto_board_render_failed",
        pages => lists:usort([Page || {Page, _Filters} <- Failed])
    }),
    State#{failing := true}.
