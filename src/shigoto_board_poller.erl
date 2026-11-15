-module(shigoto_board_poller).
-moduledoc """
Renders the live regions once per refresh tick and fans the result out to the
open streams.

A stream subscribes with the view it shows (`{Page, Filters, Role}`). Every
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

-type view() :: {Page :: atom(), Filters :: map() | undefined, shigoto_board_auth:role()}.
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
    try gen_server:call(?MODULE, {subscribe, View}) of
        {ok, Poller} when is_pid(Poller) -> {ok, Poller};
        _ -> {error, too_many_streams}
    catch
        exit:_ -> {error, unavailable}
    end.

-doc "Number of streams currently subscribed.".
-spec stream_count() -> non_neg_integer().
stream_count() ->
    case gen_server:call(?MODULE, stream_count) of
        Count when is_integer(Count), Count >= 0 -> Count
    end.

-spec init([]) -> {ok, state()}.
init([]) ->
    {ok, #{subscribers => #{}, timer => undefined, failing => false}}.

-spec handle_call(term(), gen_server:from(), state()) -> {reply, term(), state()}.
handle_call({subscribe, Requested}, {Pid, _Tag}, State = #{subscribers := Subscribers}) ->
    HasRoom =
        is_map_key(Pid, Subscribers) orelse map_size(Subscribers) < shigoto_board:max_streams(),
    case view(Requested) of
        {ok, View} when HasRoom ->
            _ = erlang:monitor(process, Pid),
            {reply, {ok, self()}, schedule(State#{subscribers := Subscribers#{Pid => View}})};
        _ ->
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
    Failed = [View || View := Pids <- audiences(Subscribers), not broadcast(View, Pids)],
    {noreply, schedule(report(Failed, State#{timer := undefined}))};
handle_info({'DOWN', _Ref, process, Pid, _Reason}, State = #{subscribers := Subscribers}) ->
    {noreply, State#{subscribers := maps:remove(Pid, Subscribers)}};
handle_info(_Info, State) ->
    {noreply, State}.

-spec view(term()) -> {ok, view()} | error.
view({Page, undefined, Role}) when is_atom(Page) -> role({Page, undefined}, Role);
view({Page, Filters, Role}) when is_atom(Page), is_map(Filters) -> role({Page, Filters}, Role);
view(_) -> error.

-spec role({atom(), map() | undefined}, term()) -> {ok, view()} | error.
role({Page, Filters}, operator) -> {ok, {Page, Filters, operator}};
role({Page, Filters}, viewer) -> {ok, {Page, Filters, viewer}};
role(_View, _Role) -> error.

-spec audiences(#{pid() => view()}) -> #{view() => [pid()]}.
audiences(Subscribers) ->
    maps:groups_from_list(
        fun({_Pid, View}) -> View end, fun({Pid, _View}) -> Pid end, maps:to_list(Subscribers)
    ).

%% Renders `View` once and sends the frame to every stream showing it.
-spec broadcast(view(), [pid()]) -> boolean().
broadcast(View, Pids) ->
    case frame(View) of
        {ok, Frame} ->
            _ = [Pid ! {shigoto_board_frame, Frame} || Pid <- Pids],
            true;
        error ->
            false
    end.

-spec schedule(state()) -> state().
schedule(State = #{subscribers := Subscribers, timer := undefined}) when
    map_size(Subscribers) > 0
->
    State#{timer := erlang:send_after(shigoto_board:refresh_ms(), self(), tick)};
schedule(State) ->
    State.

-spec frame(view()) -> {ok, binary()} | error.
frame({Page, Filters, Role}) ->
    try
        Inner = shigoto_board_page_controller:page_inner(Page, Filters, Role),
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
        pages => lists:usort([Page || {Page, _Filters, _Role} <- Failed])
    }),
    State#{failing := true}.
