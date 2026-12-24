# shigoto_board

A live web dashboard for [Shigoto](https://github.com/Taure/shigoto), the
PostgreSQL job queue for Erlang and Elixir: queues, workers, jobs, batches,
cron and failures, with retry, cancel and pause from the browser.

It is a [Nova](https://github.com/novaframework/nova) app that mounts on your
existing Nova listener. Pages are server-rendered and repainted over SSE with
[Datastar](https://github.com/starfederation/datastar): no build step, no
client framework, `datastar.js` served from the board itself.

## Installation

shigoto_board is not on Hex yet. Add it as a git dependency, pinned to a
commit:

```erlang
{deps, [
    {shigoto_board, {git, "https://github.com/Taure/shigoto_board.git", {ref, "<commit>"}}}
]}.
```

The board needs Shigoto 3.0.6 or later. See [CHANGELOG.md](CHANGELOG.md) for
what changes for a host when upgrading.

## Configuration

Mount it as a Nova app and set the prefix in its own environment, not in the
`nova_apps` entry (Nova would add it twice):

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
| `max_streams_per_client` | `10` | Live streams one client may have open at once. A client is the `shigoto_board_client` the auth hook put in its `AuthData`, otherwise the peer address. See [Live streams](#live-streams). |
| `max_page` | `400` | Last page of the jobs list. A request for a later page gets `400`. |
| `stream_lifetime_ms` | `300000` | How long one live stream stays open before the browser reconnects and is authenticated again. |
| `redact` | key list, see [Redaction](#redaction) | What of a job's args, meta and errors is masked. |
| `redrive_all_max` | `100` | How many discarded jobs one confirmed "Redrive all" puts back, newest first. At most `1000`. |
| `confirm_secret` | random per node | Key for the "Redrive all" confirmation, a binary of at least 32 bytes. Set it, the same on every node, when several nodes serve the board behind one address. |
| `trusted_origins` | `[]` | Extra origins accepted for actions, each a lower-case binary `http://host[:port]` or `https://host[:port]`. See [Actions and CSRF](#actions-and-csrf). |

An option that is set to a value the board cannot use is not replaced by its
default: the board refuses to start
(`{shigoto_board_refusing_to_start, {invalid_option, Option, Expected}}`) and
to mount (`{shigoto_board_refusing_to_mount, {invalid_option, Option, Expected}}`),
and logs `shigoto_board_refusing_to_start` or `shigoto_board_refusing_to_mount`
with the option and what was expected, never the value. What is accepted:

| Key | Accepted |
| --- | --- |
| `prefix` | a binary or a string that is empty or starts with `/`, does not end in `/` and holds no space or control character |
| `refresh_ms`, `stream_lifetime_ms` | an integer above 0 |
| `max_streams`, `max_streams_per_client` | an integer from 0 |
| `max_page` | an integer from 1 to 100000 |
| `redrive_all_max` | an integer from 1 to 1000 |
| `confirm_secret` | a binary of at least 32 bytes (a string is refused) |
| `trusted_origins` | a list of binaries as above (strings are refused) |
| `redact` | a list of atoms and non-empty binaries, `all`, or `{Module, Function}` exported with one argument |

These are fixed and not options: a page of jobs holds 25, a "Redrive all"
confirmation lasts 60 seconds, an open stream asks the auth hook again every
30 seconds, and the lengths values are cut to are listed under
[Redaction](#redaction).

## Security

### Who the board is for

Anyone the `auth` hook lets through can read job arguments, metadata and error
text, and, unless the hook says otherwise, pause and resume queues and retry,
cancel and redrive jobs. Treat it as an operator tool: put it behind
authentication and give access only to people who are allowed to do those
things in production. The board has no users of its own: who may look and who
may act is decided by the hook, see [Viewing and acting](#viewing-and-acting).

Data shown on the board comes from the job table. Worker and queue names, args,
tags and error text are treated as untrusted: all output is escaped and nothing
from a job is ever part of a script expression.

### Before you expose it

A checklist for the host. Each point is explained in the section it names.

1. **`auth` is a callback that checks who is asking.** `{auth, none}` is only
   for a board that something in front of it already authenticates for every
   request: a listener bound to a private interface, or a reverse proxy that
   authenticates. A network that is merely internal is not that. It is
   refused when Nova's environment is `prod` or `production`. See
   [Authentication](#authentication-required).
2. **People who may look are told from people who may act.** Answer
   `{true, #{shigoto_board_read_only => true}}` for a viewer, or give the hook
   two arguments and decide per attempt. A hook with one argument that wants
   to decide for itself goes by the method: every action is a `POST`, every
   page, stream and asset a `GET`, so anything that is not a `GET` is an
   action. Do not go by the path: the prefix is a setting and a path can be
   written in more than one way. The marker is the atom `true` or `false`:
   with anything else the request is refused. See
   [Viewing and acting](#viewing-and-acting).
3. **The board is served over HTTPS.** The pages hold job data, a basic-auth
   hook sends its credentials with every request, the CSRF cookie is `Secure`
   only over HTTPS, and browsers leave out `Sec-Fetch-Site` over plain HTTP.
   See [Actions and CSRF](#actions-and-csrf).
4. **The release has cowboy 2.21.0 and cowlib 2.22.0 or later.** Check with
   `rebar3 tree`; a host's own deps decide. See [How it works](#how-it-works).
5. **Job data is not shown to people who should not see it.** With a Shigoto
   encryption key set the board shows no args, meta, tags or error text, and
   it shows none of a job that is stored encrypted when it has no key itself.
   Without one, set `redact` to `all`, to your own key list or to a hook when
   args hold credentials or personal data: the default list is a safety net.
   See [Redaction](#redaction).
6. **There is no `secure` on the `nova_apps` entry**, least of all
   `secure => false`, which turns the hook off.
7. **Host plugins expect requests that are not authenticated yet.** A
   `pre_request` plugin of the host runs before the board's hook, also for the
   board's paths.
8. **Behind a reverse proxy** the hook names the client
   (`shigoto_board_client`) or `max_streams_per_client` is raised, and
   `trusted_origins` lists the public origin if the proxy rewrites `Host` and
   the board is reached over plain HTTP. See [Live streams](#live-streams).
   The listener keeps a finite `send_timeout` (ranch's default is 30 seconds):
   it is what ends a stream whose client has stopped reading.
9. **With several nodes behind one address** `confirm_secret` is set, the same
   on each.

### Authentication (required)

The board can pause queues and retry, cancel or redrive jobs, so it does not
mount until the host has decided who may reach it. `auth` must be one of:

- `{Module, Function}` - a hook the board calls before every page, stream,
  action and asset request, exported as `Module:Function(Req)` or
  `Module:Function(Req, Attempt)`. It returns what a Nova security callback
  returns: `true` or `{true, AuthData}` to let the request through, or
  `{false, Status, Headers}` / `{redirect, Path}` to stop it.
- `none` - the explicit opt-out, for a board that is already protected some
  other way (a private listener, an authenticating reverse proxy). The board
  logs a warning when it mounts like this.

With `auth` missing or set to anything else, building the routes fails with
`{shigoto_board_refusing_to_mount, Reason}` and Nova does not start. A hook
that is not exported with one or two arguments is rejected the same way.

`none` is not accepted in production. When the node's Nova environment
(`{nova, [{environment, prod}]}` in `sys.config`) is `prod` or `production`,
the board refuses to mount with
`{shigoto_board_refusing_to_mount, {auth_none_in_production, prod}}` and to
start with `{shigoto_board_refusing_to_start, {auth_none_in_production, prod}}`.
A board that a proxy or a private listener protects in production says so with
a hook of its own, which is one line and can be found by whoever reads the
config:

```erlang
behind_the_proxy(_Req) -> true.
```

Nova v0.19.0 takes a node that does not set its environment to be `prod`, so
`none` also needs the host to name a development environment.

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
board's hook, and `auth` must still be set. That includes
`secure => false`: it turns the hook off, so never set it for this
app. A `secure` callback is called with the request only, for every route.

### Viewing and acting

A hook with one argument is not told what a request is about to do, so
whoever it lets through can do everything. Two things let a host tell people
who may look from people who may act.

A hook with two arguments is told the attempt: `view` for a page, a live
stream or an asset, and `{action, Action}` for a request that changes
something, where `Action` is `pause_queue`, `resume_queue`, `retry_job`,
`cancel_job`, `redrive_job` or `redrive_all`.

A hook of either arity can answer `{true, AuthData}` with
`shigoto_board_read_only => true` in the `AuthData` map. That request is
read-only: its pages and live streams come without the action buttons, and
every action it sends is answered `403`, whatever the hook answered for it.
A `secure` override on the `nova_apps` entry can mark a request the same way.

The marker is the atom `true` or `false`. A hook that answers anything else
under that key, `~"true"` from a decoded token or `1` from a config file, has
not said what it meant, so the request is refused with `403`, for viewing as
well, and `shigoto_board_auth_data_invalid` is logged as a warning with the
key and the path, never the value. The same event is logged, once per node,
for a `shigoto_board_client` that is not an atom or a binary of 1 to 255
bytes; such a client is counted by its peer address.

```erlang
-module(my_app_board_auth).
-export([by_role/2]).

by_role(Req, Attempt) ->
    case {nova_session:get(Req, ~"role"), Attempt} of
        {{ok, ~"operator"}, _} -> true;
        {{ok, ~"support"}, {action, retry_job}} -> true;
        {{ok, ~"support"}, {action, _}} -> {false, 403, #{}};
        {{ok, ~"support"}, view} -> true;
        {{ok, ~"auditor"}, _} -> {true, #{shigoto_board_read_only => true}};
        _ -> {redirect, "/login"}
    end.
```

Here an operator may do everything, support may look and retry single jobs
(the other buttons are shown and answer `403`), and an auditor gets the
read-only board.

`retry_job` and `redrive_job` are the same thing to Shigoto: both put a job
back that is discarded or cancelled. A hook that allows `retry_job` and
refuses `redrive_job` still lets its user redrive any discarded job by its id.

The callback runs when a request arrives, and again for a live stream while
it is open, see [Live streams](#live-streams).

The examples read the role from `nova_session`. The attributes of Nova's
`session_id` cookie are the host's to set; the board does not rely on them.

### Live streams

Every open page holds one stream. `max_streams` bounds them over all viewers
and `max_streams_per_client` per client, so one client cannot take every slot.
The board counts a client by the peer address of the connection. Behind a
reverse proxy that is the proxy's address for everyone, so the per-client limit
is then one limit for all: have the auth hook name the client instead,

```erlang
{true, #{shigoto_board_client => UserId}}
```

or raise `max_streams_per_client` to `max_streams`. The board does not read
`X-Forwarded-For`.

A stream is sent its next frame when the one before is written to the client.
A client that reads slowly holds one frame and misses the ticks in between; it
does not make the board queue frames for it.

An open stream asks the auth hook about itself again every 30 seconds, and
right after any action on the board, with the attempt `view` and the request
it was opened with. It ends when the hook no longer lets it through, when the
hook raises, or when the answer has changed between operator and viewer; the
browser then opens it again and gets what it is now allowed. So a hook that
looks its user up, in a session store or a table, takes a login away from an
open stream within 30 seconds. A hook that only checks what the request
carried, such as a basic-auth header, answers the same until the stream is
opened again, at the latest after `stream_lifetime_ms`. Nothing is asked again
with `{auth, none}`.

The lifetime is checked between frames. A client that stops reading is ended
by the listener's `send_timeout`, so keep that finite.

### Actions and CSRF

The pause, resume, retry, cancel and redrive routes are `POST` only and are
refused with `403` unless the request

- is same-origin: `Sec-Fetch-Site: same-origin`, or, when the browser does not
  send that header, an `Origin` naming the host and port the request was sent
  to (its `Host` header, or `:authority` on HTTP/2; `Origin: null` never
  matches, `X-Forwarded-Host` is not read), and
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

"Redrive all" takes two requests. The first changes nothing: the board answers
with how many discarded jobs it is about and a button to confirm. Only a
request carrying that confirmation redrives, and it redrives at most that many
jobs, newest first, never more than `redrive_all_max` and none that is newer
than the ones asked about. With more discarded jobs than that, ask again for
the next batch. A confirmation is valid for 60 seconds, once, for the browser
that asked (and the client the auth hook named, when it names one) and on the
node that issued it; see `confirm_secret` for a board served by several nodes.
It covers exactly the jobs the question was about, each with the number of
runs it had then: if one of them has run since, or another job has been
discarded among them, nothing is redriven and the board asks again. A
confirmation sent a second time is answered with a notice and changes
nothing. If Shigoto fails on a job the board stops there and says how many it
had redriven. The answer counts the jobs that are no longer discarded.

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

- a list of key names (default `password`, `passwd`, `passphrase`, `secret`,
  `token`, `credential`, `authorization`, `cookie`, `session`, `signature`,
  `private`, `apikey`, and the short names `key`, `pwd`, `pass`, `pin`, `jwt`,
  `otp`, `ssn`, `cvv`, `iban`) - in args and meta the value of every key that
  one of them matches, at any depth and in any case, is shown as `[redacted]`.
  String values, tags and error text are scanned for the same names followed by
  a value (`token=...`, `"password":"..."`, `secret => ...`), for
  `Bearer`/`Basic` credentials and for the user part of a URL
  (`postgres://app:...@db`). `[]` turns it off.
- `all` - args, meta, tags and error text are never shown.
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
`[encrypted]` and tags and error text as `[redacted]` for every job, because
both are stored unencrypted and an error can quote the decrypted arguments.
A job whose args, meta or result is stored encrypted is shown the same way by
a node that has no key, so a board served from a node that runs no jobs hides
the same jobs.
Use a `{Module, Function}` hook to show more.

A name of four letters or fewer matches a whole word of a key, or that word
with an `s` after it; a longer name matches anywhere in it. Words are what
stands between `_`, `-`, `.`, digits and any other byte that is not a letter,
and a change of case starts a new word. A name with anything but letters in it
matches anywhere.

| Key | Shown or masked | Why |
| --- | --- | --- |
| `className`, `processName`, `keyword`, `monkey`, `footprint`, `bypass`, `shipping` | shown | no word of the key is `ssn`, `key`, `otp`, `pass` or `pin` |
| `ssn`, `SSN`, `user_ssn`, `userSsn`, `pwd`, `db_pwd`, `otp`, `cvv`, `iban`, `customerIban` | masked | a whole word is a short name |
| `key`, `api_key`, `apiKey`, `x-api-key`, `unique_key`, `api_keys`, `pin`, `pass` | masked | a whole word is `key`, `pin` or `pass` |
| `apikey`, `accessToken`, `clientsecret`, `password_hash` | masked | a longer name is part of the key |
| `max_tokens`, `sessions_count` | masked | `token` and `session` are longer names, and match anywhere |

Matching is by name. A secret stored under an unremarkable key is shown, and so
is personal data such as an email address in a tag, so use `all` or a hook when
the default is not enough, and set your own list when it hides too much.

The board reads a bounded part of a job, whoever decided what is shown. An args
or meta document of more than 262144 bytes is shown as `[N bytes, not shown]`.
A string in args or meta and an error text are cut to 2048 bytes, a key or a tag
to 256, and marked ` ... [N bytes, cut]`; of a job's tags the first 256 are
shown. A value is cut first and masked after that, and a secret the cut falls
inside of is masked as a whole.

### Browser policy

Pages are sent with `Content-Security-Policy: default-src 'none'` plus
same-origin script, style, image, connect and form sources, `frame-ancestors
'none'`, `X-Content-Type-Options: nosniff` and `Cache-Control: no-store`.
`script-src` includes `'unsafe-eval'` because Datastar compiles its attribute
expressions at runtime; inline scripts and inline styles stay blocked. With
`'unsafe-eval'` the policy does not stop script that reaches a Datastar
attribute, so it is a backstop: the defence is that every value is escaped and
none is ever part of an expression. The stylesheet and `datastar.js` are served
from the board's own routes, never from a CDN.

## Pages

- **Overview** - Global job counts, queue health, stale jobs
- **Queues** - Per-queue stats with pause/resume controls. A queue with rows
  whose state is none of Shigoto's shows how many, as `N in an unknown state`:
  something other than Shigoto wrote them and no queue will claim them.
- **Workers** - Per-worker statistics
- **Jobs** - Searchable job list with filter, pagination, expandable detail, retry/cancel.
  A job has the button Shigoto can act on: Retry when it is discarded or
  cancelled, Cancel while it is available, executing or retryable.
  The error history tells a failed attempt from a job Shigoto put back because
  the node could not run it (worker not loaded, a resilience gate that did not
  answer): a put-back is listed with its reason and is not counted as an error.
  **Runs** is how many times a node took the job, runs that snoozed or were
  given back included, with how many more it may take before a failure
  discards it. Shigoto raises `max_attempts` each time it gives a run back, so
  the two counters are not shown as a fraction.
- **Batches** - Active batch monitoring
- **Cron** - Configured cron entries
- **Failures** - Stale (zombie) jobs with heartbeat detail
- **Dead-Letter** - Discarded jobs with per-job redrive (retry) and a confirmed,
  bounded "Redrive all"

While Shigoto refuses one of its own settings (it raises
`{shigoto_config, {invalid, Setting, Value}}` where the setting is read), a page
names the setting in place of its tables. The value is not shown.

When Shigoto answers an error to what a page reads, typically because the
database cannot be reached, the page says that it could not be read and why
(an SQLSTATE or the tag of the error, as for actions) in place of its tables,
and the live stream puts the tables back when the read works again.

For metrics and alerting, see
[shigoto_metrics](https://github.com/Taure/shigoto_metrics).

Each page server-renders a first-paint snapshot, then a `data-init` SSE stream
(`/<prefix>/sse/:page`) repaints the `#page` region. One process renders each
distinct view once per `refresh_ms` and sends the frame to every stream showing
it, so database load follows the number of different views open, not the number
of browsers. The jobs filter/page state rides as query params on the stream
URL. Mutations (pause/resume, retry, cancel, redrive) post back and return a
one-shot Datastar patch.

Nova must be v0.17.0 or later; the board pins v0.19.0, which asks for cowboy
2.21 and cowlib 2.22, the first pair without known advisories. A host's own
top-level deps decide what it runs, so check with `rebar3 tree` that it gets
cowboy 2.21.0 and cowlib 2.22.0 or later.

## Tests

`rebar3 eunit` needs nothing else: Shigoto is mocked.

`rebar3 ct` runs the board over HTTP against Shigoto on PostgreSQL, every
page, every live stream and every action. With an encryption key set it
checks that nothing Shigoto encrypts reaches a page, a stream or the answer to
an action, also on a node that does not have the key. It needs the database
of `docker-compose.yml`:

```sh
docker compose up -d --wait
rebar3 ct
docker compose down
```

The database listens on port 5562; set `SHIGOTO_BOARD_TEST_DB_PORT` for both
commands to use another.

## Licence

shigoto_board is licensed under Apache-2.0, see [LICENSE](LICENSE).

It ships one file that is not its own: `priv/static/assets/js/datastar.js` is
[Datastar](https://github.com/starfederation/datastar) v1.0.0, Copyright ©
Star Federation, under the MIT License. The notice is beside it, in
`priv/static/assets/js/datastar.js.LICENSE`, and travels with the package. The
board serves the script itself and loads nothing from another host.
