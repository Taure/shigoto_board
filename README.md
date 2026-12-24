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

## Configuration

Mount it as a Nova app and set the prefix in its own environment, not in the
`nova_apps` entry (Nova would add it twice):

```erlang
{my_app, [
    {nova_apps, [{shigoto_board, #{}}]}
]},
{shigoto_board, [
    {prefix, "/jobs"},
    {refresh_ms, 2000}
]}
```

- `prefix` - URL prefix the board is served under (default `/shigoto`).
- `refresh_ms` - how often the live regions repaint (default `2000`).

## Access

The board has no login of its own, and its actions (retry, cancel, pause,
redrive) change jobs. Serve it only on an internal listener or behind a proxy
that authenticates.

## Pages

- **Overview** - job counts, queue health, stale jobs
- **Queues** - per-queue stats, pause and resume
- **Workers** - per-worker stats
- **Jobs** - search, filter, paginate, expand, retry, cancel
- **Batches** - active batches
- **Cron** - configured cron entries
- **Failures** - stale jobs with heartbeat detail
- **Dead-Letter** - discarded jobs, redrive one or all

For metrics and alerting, see
[shigoto_metrics](https://github.com/Taure/shigoto_metrics).

## License

Apache-2.0, see [LICENSE](LICENSE).
