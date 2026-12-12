# Local event API

GADHD accepts work from other programs on your Mac.
The API listens on `127.0.0.1` only.
It never opens a port to the network.

Scripts, Shortcuts, mail rules, and tests send JSON signals.
GADHD applies each signal like a signal from any `WorkSourceAdapter`.

## Start the API

The API starts at launch when the saved setting `localAPIEnabled` is on.
The default setting is on, with port `48120`.
A launch option starts the API on another port for one run.

The same loopback server exposes authenticated MCP tools.
See [GADHD MCP server](mcp.md) for the endpoint, scopes, tools, and connection examples.

| Launch option | Environment variable | Effect |
|---|---|---|
| `--api-port <port>` | `GADHD_API_PORT` | Starts the API on this port. Port `0` picks a free port. This option wins over the saved port. |
| `--db-path <path>` | `GADHD_DB_PATH` | Opens this SQLite file instead of the default `graph.sqlite`. |
| `--manifest-path <path>` | `GADHD_MANIFEST_PATH` | Reads and saves settings in this JSON file. |
| `--disable-remote-sync` | `GADHD_DISABLE_REMOTE_SYNC=1` | Never reads GitHub or Azure DevOps. The run also ignores `--connect-github-cli`. |

A command-line option wins over its environment variable.
Use `--db-path`, `--manifest-path`, and `--disable-remote-sync` together for an isolated run.

## Routes

| Request | Response |
|---|---|
| `GET /v1/health` | `200` with `status`, `dbPath`, `taskCount`, `port`, and `actingTaskID`. `actingTaskID` is `null` when no task is acting. |
| `GET /v1/tasks` | `200` with `count` and `tasks`. Dates use ISO-8601. |
| `POST /v1/signals` | `200` with `ingested` and `taskIDs`. `500` with `error` when GADHD cannot save the signals. |
| `POST /v1/events` | The same as `POST /v1/signals`. |

A request without a loopback `Host` header returns `403`, on every route.
An unknown path returns `404`.
Another method on a known path returns `405` with an `Allow` header.
A `POST` with an `Origin` header returns `403`.

Every response is JSON with `Connection: close`.
An error response has the form `{"error": "..."}`.

### Task filters

| Query parameter | Value |
|---|---|
| `state` | `idle`, `acting`, `deferred`, `forgotten`, or `done`. |
| `source` | A provider (`github`, `azureDevOps`, `local`, `external`) or an adapter ID such as `mail:graph`. |
| `limit` | A positive whole number. |

## Signals

Send one JSON object or an array of objects.
Each object has a `type`.
An array is all or nothing: one invalid object returns `400` and GADHD ingests no signal.

`ingested` is the number of signals that changed a task and that GADHD saved.
`taskIDs` lists only the tasks that changed.
A signal for an unknown task changes nothing.
If GADHD cannot save the signals, the response is `500` with `{"error": "..."}`.

### `upsert`

| Field | Rule |
|---|---|
| `id` | Optional. GADHD creates `ext:<sourceID>:<uuid>` when you omit it. Send the same `id` again to update the item. |
| `sourceID` | Optional. Default `external:api`. |
| `kind` | `issue`, `pullRequest`, or `idea`. Default `idea`. |
| `title` | Required. |
| `url`, `repository`, `organization` | Optional text. |
| `labels`, `people` | Optional lists of text. |
| `roles` | Optional list of `assigned`, `authored`, `reviewer`, or `local`. |
| `updatedAt` | Optional ISO-8601 date. Default is now. |

### `comment` (alias `activity`)

| Field | Rule |
|---|---|
| `taskID` | Required. |
| `sourceID` | Optional. Default `external:api`. GADHD keeps each `eventID` per `sourceID`, so two sources can use the same `eventID`. |
| `eventID` | Optional. GADHD ignores an `eventID` that it already stored for the same `sourceID`. |
| `author` | Optional. Default `External`. |
| `authorKind` | `human`, `viewer`, `bot`, or `system`. Default `human`. |
| `preview` | Required. |
| `url` | Optional. Default is the URL of the task, then `https://localhost/event`. |
| `occurredAt` | Optional ISO-8601 date. Default is now. |

### `status`

| Field | Rule |
|---|---|
| `taskID` | Required. |
| `summary` | Required. |
| `remoteState` | Optional: `open`, `closed`, or `merged`. |
| `labels` | Optional list of text. It replaces the labels of the task. |
| `occurredAt` | Optional ISO-8601 date. Default is now. |

### `closed`

| Field | Rule |
|---|---|
| `taskID` | Required. |
| `state` | `closed` or `merged`. Default `closed`. |
| `occurredAt` | Optional ISO-8601 date. Default is now. |

## Limits and safety

- The body limit is 1 MB. A larger body returns `413`.
- A request body needs a `Content-Length` header. A chunked body returns `501`.
- The `/v1/signals` and `/v1/events` routes have no sign-in. Any program on this Mac can send signals.
- The `/mcp` route requires a bearer token.
- A browser adds an `Origin` header to a cross-site request. The API rejects such a `POST` with `403`, so a web page cannot send signals.
- The API accepts only a loopback `Host` header: `127.0.0.1` or `localhost`, with no port or with the API port. A missing, foreign, or repeated `Host` header returns `403`. This stops DNS rebinding, where a web page reads the API through its own host name.
- `curl`, Shortcuts, Python, and `URLSession` send no `Origin` header and a loopback `Host` header. They work as before.
- Turn the API off when you do not need it. Set `localAPIEnabled` to `false` in the settings.
