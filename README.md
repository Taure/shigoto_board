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
    {auth, {my_app_board_auth, operators_only}}
]}
```

`shigoto_board` must be a started application (list it in your release or
`.app.src`): it owns the process that feeds the live streams.

| Key | Default | Meaning |
| --- | --- | --- |
| `auth` | no default, **required** | Who may reach the board. See [Authentication](#authentication-required). |
| `prefix` | `"/shigoto"` | URL prefix the board is mounted under. Set it here only: a `prefix` on the `nova_apps` entry is prepended on top of it and breaks the board's links. |
| `refresh_ms` | `2000` | How often the live regions repaint. |
| `max_streams` | `50` | Live streams open at once, over all viewers. Further streams get `503`; the page still renders, it just does not update. |
| `stream_lifetime_ms` | `300000` | How long one live stream stays open before the browser reconnects and is authenticated again. |
| `redact` | key list, see [Redaction](#redaction) | What of a job's args, meta and errors is masked. |
| `trusted_origins` | `[]` | Extra origins accepted for actions. See [Actions and CSRF](#actions-and-csrf). |

## Security

### Who the board is for

Anyone who can reach the board can pause and resume queues, retry, cancel and
redrive jobs, and read job arguments, metadata and error text. Treat it as an
operator tool: put it behind authentication and give access only to people who
are allowed to do those things in production. The board itself has no users,
roles or read-only mode.

Data shown on the board comes from the job table. Worker and queue names, args,
tags and error text are treated as untrusted: all output is escaped and nothing
from a job is ever part of a script expression.

### Authentication (required)

The board can pause queues and retry, cancel or redrive jobs, so it does not
mount until the host has decided who may reach it. `auth` must be one of:

- `{Module, Function}` - a Nova security callback (the `security` value of a
  route group). The board puts `fun Module:Function/1` on its route group, so Nova calls it before every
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
    case {application:get_env(my_app, board_login), cowboy_req:header(~"authorization", Req)} of
        {{ok, {User, Password}}, <<"Basic ", Given/binary>>} when
            is_binary(User), is_binary(Password)
        ->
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
board's callback, and `auth` must still be set. That includes
`secure => false`: it turns the board's callback off, so never set it for this
app.

The callback runs when a request arrives. A live stream is therefore checked
when it opens and again each time it reconnects, at the latest every
`stream_lifetime_ms`.

### Actions and CSRF

The pause, resume, retry, cancel and redrive routes are `POST` only and are
refused with `403` unless the request

- is same-origin: `Sec-Fetch-Site: same-origin`, or, when the browser does not
  send that header, an `Origin` naming the host the request was sent to, and
- carries the `x-csrf-token` header with the value of the `shigoto_board_csrf`
  cookie.

Pages issue the cookie (`HttpOnly`, `SameSite=Strict`, scoped to the prefix,
`Secure` over HTTPS) and the buttons send the token back, so nothing needs to
be configured. Scripts cannot drive the board with a bare `POST`; call the
`shigoto` API from your own code instead.

Current browsers omit `Sec-Fetch-Site` only over plain HTTP on a host other
than localhost. If the board is served that way behind a proxy that rewrites `Host`,
list the public origin:

```erlang
{trusted_origins, [~"http://ops.internal.example"]}
```

A queue name in an action must be one of the queues Shigoto is configured with
and a job id must be a positive integer.

When Shigoto refuses an action or fails while doing it, the page says so in a
notice above the tables, for example `Could not retry job 42: the database
refused it (SQLSTATE 57014).` The notice names an SQLSTATE, an invalid Shigoto
setting or the tag of the error, never the values in it: a database error can
quote the row. The same is logged as `shigoto_board_action_failed`. Pausing or
resuming a queue that has no process on the node serving the board is reported
as not running on this node.

### Redaction

Job arguments often hold credentials and personal data, and error text is the
printed crash reason, which can repeat them. Before a job is shown, `redact`
decides what is masked:

- a list of key names (default `password`, `passwd`, `secret`, `token`,
  `authorization`, `credential`, `cookie`, `key`) - in args and meta the value
  of every key whose name contains one of them, at any depth and in any case,
  is shown as `[redacted]`. String values and error text are scanned for the
  same names followed by a value (`token=...`, `"password":"..."`,
  `secret => ...`) and for `Bearer`/`Basic` credentials. `[]` turns it off.
- `all` - args, meta and error text are never shown.
- `{Module, Function}` - `Module:Function(Job)` returns the job map to show and
  the board masks nothing else. If it fails, nothing is shown.

```erlang
{redact, [password, token, secret, ssn, iban]}
```

Independently of `redact`, the meta keys Shigoto keeps for itself (those that
start with `_shigoto`, such as `_shigoto_deps` and `_shigoto_carrier`) are never
shown, and a value Shigoto encrypted is shown as `[encrypted]`, also when a
hook returns it.
While Shigoto has an encryption key configured, args and meta are shown as
`[encrypted]` and error text as `[redacted]` for every job, because errors are
stored unencrypted and can quote the decrypted arguments. Use a
`{Module, Function}` hook to show more.

Matching is by name. A secret stored under an unremarkable key is shown, so
use `all` or a hook when the default is not enough.

### Browser policy

Pages are sent with `Content-Security-Policy: default-src 'none'` plus
same-origin script, style, image, connect and form sources, `frame-ancestors
'none'`, `X-Content-Type-Options: nosniff` and `Cache-Control: no-store`.
`script-src` includes `'unsafe-eval'` because Datastar compiles its attribute
expressions at runtime; inline scripts stay blocked. The stylesheet and
`datastar.js` are served from the board's own routes, never from a CDN.

## Pages

- **Overview** - Global job counts, queue health, stale jobs
- **Queues** - Per-queue stats with pause/resume controls. A queue with rows
  whose state is none of Shigoto's shows how many, as `N in an unknown state`:
  something other than Shigoto wrote them and no queue will claim them.
- **Workers** - Per-worker statistics
- **Jobs** - Searchable job list with filter, pagination, expandable detail, retry/cancel.
  The error history tells a failed attempt from a job Shigoto put back because
  the node could not run it (worker not loaded, a resilience gate that did not
  answer): a put-back is listed with its reason and is not counted as an error.
- **Batches** - Active batch monitoring
- **Cron** - Configured cron entries
- **Failures** - Stale (zombie) jobs with heartbeat detail
- **Dead-Letter** - Discarded jobs with per-job and bulk redrive (retry)

While Shigoto refuses one of its own settings (it raises
`{shigoto_config, {invalid, Setting, Value}}` where the setting is read), a page
names the setting in place of its tables. The value is not shown.

## How it works

Each page server-renders a first-paint snapshot, then a `data-init` SSE stream
(`/<prefix>/sse/:page`) repaints the `#page` region. One process renders each
distinct view once per `refresh_ms` and sends the frame to every stream showing
it, so database load follows the number of different views open, not the number
of browsers. The jobs filter/page state rides as query params on the stream
URL. Mutations (pause/resume, retry, cancel, redrive) post back and return a
one-shot Datastar patch.

Nova must be v0.17.0 or later; the board pins v0.18.3.
