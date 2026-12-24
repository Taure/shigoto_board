# Changelog

## Unreleased

### Upgrading

A host that runs the board from before this release has to look at each of
these. The README section named in brackets has the detail.

Access

- `auth` has no default any more. Set `{auth, {Module, Function}}` in the
  `shigoto_board` env, or `{auth, none}` for a board that something in front
  of it protects. Without it, with another value, or with a hook that is not
  exported with one or two arguments, the routes are not built and Nova does
  not start: `{shigoto_board_refusing_to_mount, Reason}`. `{auth, none}` logs
  a warning when it mounts. (Authentication)
- `{auth, none}` is accepted only when Nova's environment is `dev`, the one
  environment Nova itself treats as development. Anything else is refused: `{shigoto_board_refusing_to_mount, {auth_none_in_production, Env}}`
  and `{shigoto_board_refusing_to_start, {auth_none_in_production, Env}}`. A
  board behind an authenticating proxy names a hook that answers `true`.
  Nova v0.19.0 takes a node that names no environment to be `prod`.
  (Authentication)
- The hook is asked for every page, live stream, asset, heartbeat and action.
  With two arguments it is told the attempt: `view`, or `{action, Action}`
  with `pause_queue`, `resume_queue`, `retry_job`, `cancel_job`, `redrive_job`
  or `redrive_all`. Two keys of the `AuthData` it answers are read:
  `shigoto_board_read_only` and `shigoto_board_client`. (Viewing and acting)
- A request marked `shigoto_board_read_only => true` gets `403` on every
  action, and its pages have no buttons and no Actions column. The marker is
  the atom `true` or `false`; with any other value the request is refused
  with `403` and `shigoto_board_auth_data_invalid` is logged.
  `shigoto_board_client` is an atom or a binary of 1 to 255 bytes; anything
  else is ignored, with the same log event once per node, and the client is
  counted by its peer address. (Viewing and acting)
- An open live stream asks the hook again every 30 seconds and after every
  action, and ends when the answer is no, when the hook raises, or when the
  request has changed between operator and viewer. A hook is therefore called
  more often than once per request. (Live streams)

Actions

- Every action needs a same-origin request (`Sec-Fetch-Site: same-origin`, or
  an `Origin` that is the board's own or listed in `trusted_origins`) and the
  `x-csrf-token` header with the value of the `shigoto_board_csrf` cookie,
  which the pages set (`HttpOnly`, `SameSite=Strict`, scoped to the prefix).
  A script that posted to the board gets `403`; call the `shigoto` API
  instead. (Actions and CSRF)
- "Redrive all" takes two requests: a question, then a confirmation. A
  confirmation is good for 60 seconds, once, for the browser that asked and
  the client the hook named, on the node that issued it, and for exactly the
  jobs the question was about with the runs they had. It redrives at most
  `redrive_all_max` jobs (default 100). A board served by several nodes
  behind one address needs `confirm_secret`, the same on each. (Actions and
  CSRF)
- The answer to a redrive counts the jobs that are no longer discarded, and
  says so when a confirmation was already used, has run out, or no longer
  matches the discarded jobs.

Requests

- New `400` answers on the jobs page, its stream, retry, cancel and "Redrive
  all": a query string that does not parse, a control character in a name or
  a value, a `page` beyond `max_page` (default 400) or longer than 18 bytes.
  A bookmark to a later page stops working.
- Live streams are limited: `503` with `retry-after: 5` beyond `max_streams`
  (default 50) or `max_streams_per_client` (default 10; behind a proxy every
  user shares one peer address unless the hook names the client). A stream
  ends after `stream_lifetime_ms` (default 5 minutes) and the browser opens
  it again. A slow reader misses ticks. (Live streams)
- Only `<prefix>/assets/css/shigoto_board.css` and
  `<prefix>/assets/js/datastar.js` are served. The assets directory route is
  gone.
- Pages are sent with a content security policy (`default-src 'none'`,
  scripts and styles from the board only, `frame-ancestors 'none'`),
  `X-Frame-Options: DENY`, `Referrer-Policy: same-origin`, `nosniff` and
  `Cache-Control: no-store`. A host that framed the board, or added scripts
  or styles of its own to it, has to stop. Live streams and the answers to
  actions are sent with `Cache-Control: no-store` too. (Browser policy)

What is shown

- Masking is on by default. In `args` and `meta` the value of a key that a
  name of the `redact` list matches is shown as `[redacted]`; strings, tags
  and error text are scanned for `name=value` forms, `Bearer` and `Basic`
  credentials and the user part of a URL. A name of four letters or fewer
  matches a whole word of a key, a longer one anywhere in it. The default
  list is `password`, `passwd`, `passphrase`, `secret`, `token`,
  `credential`, `authorization`, `cookie`, `session`, `signature`, `private`,
  `apikey`, `key`, `pwd`, `pass`, `pin`, `jwt`, `otp`, `ssn`, `cvv`, `iban`.
  Set `redact` to your own list when that hides too much, to `[]` to turn it
  off, to `all`, or to a hook. (Redaction)
- While Shigoto has an encryption key, and for any job that is stored
  encrypted on a node that has no key, `args` and `meta` are shown as
  `[encrypted]` and tags and error text as `[redacted]`. Only a hook shows
  more. Meta keys that start with `_shigoto` are never shown.
- Values are bounded: a string or an error text is cut to 2048 bytes, a key
  or a tag to 256, a document over 262144 bytes is shown as
  `[N bytes, not shown]`, and of a job's tags the first 256 are shown and
  the rest counted.
- "Attempts" is "Runs (N left)". Retry is offered for discarded and cancelled
  jobs, Cancel for available, executing and retryable ones. A page Shigoto
  cannot read says so. Times under a minute are shown as `Ns ago`, a time
  given as text is read with its offset, and absolute times are marked UTC.

Configuration

- New options: `auth`, `max_streams`, `max_streams_per_client`, `max_page`,
  `stream_lifetime_ms`, `redact`, `redrive_all_max`, `confirm_secret`,
  `trusted_origins`. (Configuration)
- An option set to a value the board cannot use is no longer replaced by its
  default. The board refuses to start
  (`{shigoto_board_refusing_to_start, {invalid_option, Option, Expected}}`)
  and to mount. Check `confirm_secret` (a binary of at least 32 bytes) and
  `trusted_origins` (lower-case binaries) in particular. (Configuration)
- `prefix` belongs in the `shigoto_board` env only. A `prefix` on the
  `nova_apps` entry as well, as an earlier README showed, breaks the board's
  links.
- The error for a hook that is not exported names both accepted arities:
  `{auth_callback_not_exported, {Module, Function, [1, 2]}}`.

Dependencies

- Nova is pinned to v0.19.0 (v0.17.0 or later is needed), which asks for
  cowboy 2.21 and cowlib 2.22. A host's own deps decide; check
  `rebar3 tree`. (How it works)
- The Datastar SDK is pinned to v0.1.0, its first release. A host that also
  depends on `datastar` gets that version, whose builders raise on an option
  or argument they do not take.
- The board needs Shigoto 3.0.6 or later.

Logs

- New events, report maps with a `msg` key: `shigoto_board_action_failed`
  (error), `shigoto_board_render_failed` (warning),
  `shigoto_board_read_only_rejected` and `shigoto_board_csrf_rejected`
  (notice), `shigoto_board_mounted_without_auth` (warning),
  `shigoto_board_auth_data_invalid` (warning),
  `shigoto_board_refusing_to_mount` and `shigoto_board_refusing_to_start`
  (error).

### Added

- A read-only role, decided by the host's auth hook.
- Limits on live streams, per board and per client.
- A two-step "Redrive all" with a single-use confirmation.
- Masking of job arguments, metadata, tags and error text.
- A notice on the page when Shigoto refuses an action or cannot be read.
- The licence of the bundled Datastar v1.0.0 script (MIT, Copyright © Star
  Federation) beside the script in `priv`.

### Fixed

- Job data can no longer end a line of a live stream frame.
- A job with very many tags, a very large value or a very long key no longer
  slows down every open view.
- Filter labels are tied to their controls and a progress bar says what it
  measures.
