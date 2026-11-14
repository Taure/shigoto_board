# shigoto_board

Live dashboard for the [Shigoto](https://github.com/Taure/shigoto) background job system. Built with [Nova](https://github.com/novaframework/nova) and [Datastar](https://github.com/starfederation/datastar) - server-rendered HTML with live SSE updates, no build step and no client framework.

## Installation

Add to your `rebar.config`:

```erlang
{deps, [
    {shigoto_board, {git, "https://github.com/Taure/shigoto_board.git", {branch, "main"}}}
]}.
```

## Configuration

Mount the board as a Nova app and configure it in `sys.config`:

```erlang
{my_app, [
    {nova_apps, [shigoto_board]}
]},
{shigoto_board, [
    {prefix, "/jobs"},
    {auth, {my_app_board_auth, operators_only}},
    {refresh_ms, 2000}
]}
```

- `prefix` - URL prefix the board is mounted under (default `/shigoto`). Set it
  here only: a `prefix` on the `nova_apps` entry is prepended on top of it.
- `auth` - **required**, see below. There is no default.
- `refresh_ms` - how often the live regions repaint (default `2000`).

### Authentication (required)

The board can pause queues and retry, cancel or redrive jobs, so it does not
mount until the host has decided who may reach it. `auth` must be one of:

- `{Module, Function}` - a
  [Nova security callback](https://hexdocs.pm/nova/routing.html). The board puts
  `fun Module:Function/1` on its route group, so Nova calls it before every
  page, stream, action and asset request. It returns `true` or
  `{true, AuthData}` to let the request through, or `{false, Status, Headers}`
  / `{redirect, Path}` to stop it.
- `none` - the explicit opt-out, for a board that is already protected some
  other way (a private listener, an authenticating reverse proxy). The board
  logs a warning when it mounts like this.

With `auth` missing or set to anything else, building the routes fails with
`{shigoto_board_refusing_to_mount, Reason}` and Nova does not start. A callback
that is not an exported `Module:Function/1` is rejected the same way.

A complete callback using HTTP basic auth:

```erlang
-module(my_app_board_auth).
-export([operators_only/1]).

operators_only(Req) ->
    {ok, {User, Password}} = application:get_env(my_app, board_login),
    case cowboy_req:header(~"authorization", Req) of
        <<"Basic ", Given/binary>> ->
            Expected = base64:encode(<<User/binary, ":", Password/binary>>),
            same(Given, Expected) orelse challenge();
        _ ->
            challenge()
    end.

challenge() ->
    {false, 401, #{~"www-authenticate" => ~"Basic realm=\"shigoto\""}}.

same(A, B) ->
    crypto:hash_equals(crypto:hash(sha256, A), crypto:hash(sha256, B)).
```

An app with sessions would instead check the session and redirect to its login
page:

```erlang
operators_only(Req) ->
    case nova_session:get(Req, ~"role") of
        {ok, ~"operator"} -> true;
        _ -> {redirect, "/login"}
    end.
```

Nova's own `secure` option on the `nova_apps` entry
(`{shigoto_board, #{secure => fun my_auth:check/1}}`) takes precedence over the
board's callback. `auth` must still be set.

## Pages

- **Overview** - Global job counts, queue health, stale jobs
- **Queues** - Per-queue stats with pause/resume controls
- **Workers** - Per-worker statistics
- **Jobs** - Searchable job list with filter, pagination, expandable detail, retry/cancel
- **Batches** - Active batch monitoring
- **Cron** - Configured cron entries
- **Failures** - Stale (zombie) jobs with heartbeat detail
- **Dead-Letter** - Discarded jobs with per-job and bulk redrive (retry)

## How it works

Each page server-renders a first-paint snapshot, then a `data-init` SSE stream
(`/<prefix>/sse/:page`) repaints the `#page` region every `refresh_ms`. The
jobs filter/page state rides as query params on the stream URL, so each viewer
polls exactly the slice they are looking at. Mutations (pause/resume, retry,
cancel, redrive) post back and return a one-shot Datastar patch. `datastar.js` is served
self-hosted under `/<prefix>/assets/js/` behind a strict same-origin CSP.
