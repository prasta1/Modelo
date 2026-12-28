# MCP Discovery & Input Polish — Design Spec

**Date:** 2026-12-28
**Status:** Approved 2026-12-28; PR A implemented
**Issue:** #52
**Author:** Patrick + Claude

## Overview

#52 asks for a UX and curation pass over MCP server management: **discovery**
(the bundled catalog and live registry search) and **input** (adding, editing,
and testing a server). Everything works today; this pass makes it honest and
less error-prone.

Two of the issue's seven input items have already shipped, in `c975528`:

| Issue item | State |
|---|---|
| 1. Quote-aware arguments | **Done.** `MCPArguments.split` / `join` (`MCPServerConfig.swift`), tests in `MCPArgumentsTests` |
| 4. Broken manual default (filesystem at `/`) | **Done.** `addMCPServer` adds a blank, disabled row |
| 2. Test before enabling | This spec, PR C |
| 3. Env fields only shown when pre-seeded | This spec, PR C |
| 5. Registry hides remote-only servers | This spec, PR D |
| 6. Paste a JSON config | This spec, PR D |
| 7. Stale "no env-var field yet" comment | This spec, PR A (still present, `MCPServerConfig.swift:50`) |

The owner's decisions on this spec's open questions (2026-12-28):

- **Env values move to the Keychain.** Today they are plain JSON in
  UserDefaults, `GITHUB_PERSONAL_ACCESS_TOKEN` included.
- **Remote-only registry hits get wrapped in `mcp-remote`**, the same way the
  bundled Linear, Slack, and HubSpot entries already work.
- **Catalog additions:** Postgres, SQLite, Sentry, Chrome DevTools, Docker,
  and Brave Search.
- **No business connectors** (Clay, Canva). HubSpot stays, filed under CRM.

## Delivery: four PRs

Each PR lands on its own and stays well under the ~1500-line ceiling. A and B
have no dependency on each other. C builds on B (the env editor writes through
to the Keychain). D builds on A (`catalogID`).

| PR | Scope | Est. lines (incl. tests) | Needs review pause |
|---|---|---|---|
| **A. Catalog** | Taxonomy, new entries, `catalogID`, stale comment | ~300 | Config schema (+1 optional field) |
| **B. Secrets** | Env values → Keychain, one-time migration | ~250 | **New invariant:** no secret in UserDefaults |
| **C. Input** | Env editor on every server, Test connection, path picker, copy command | ~450 | UI |
| **D. Discovery** | Remote registry hits, paste-JSON import, id-based dedup | ~450 | UI |

Suggested order: A → B → C → D. A is cheap and makes the catalog coherent
before the UI work points people at it.

---

## PR A — Catalog

### Taxonomy

Replace first-seen category order with an explicit, ordered list. Each entry's
category must be one of these, which a test checks:

```swift
enum MCPCategory: String, CaseIterable, Sendable {
    case dev = "Dev", data = "Data", web = "Web", files = "Files",
         reasoning = "Reasoning", productivity = "Productivity",
         comms = "Comms", crm = "CRM", ai = "AI/ML", mac = "Mac"
}
```

`MCPCatalogEntry.category` becomes `MCPCategory?`. Registry hits used the
made-up category "Registry"; they never appear under the category pills (they
have their own section), so they get `nil` instead of a fake category.

Re-filing the current 16:

| Entry | Was | Now |
|---|---|---|
| Notion, Linear | Dev | Productivity |
| Slack | Dev | Comms |
| HubSpot | Dev | CRM |
| Hugging Face | Dev | AI/ML |
| Git, GitHub, Context7 | Dev | Dev (unchanged) |
| Others | — | unchanged |

### New entries

Picked on 2026-12-28 from npm/PyPI metadata and each project's documented
usage. The official Postgres, SQLite, and Brave reference servers were
archived upstream, so these use maintained successors. **Not yet launched:**
each is connected once in the running app before the PR merges.

| Entry | Category | Command | Setup | Package (latest release) |
|---|---|---|---|---|
| Postgres | Data | `uvx postgres-mcp --access-mode=restricted` | needsKey `DATABASE_URI` | Crystal DBA's Postgres MCP Pro (0.4.0, 2026-12) |
| SQLite | Data | `npx -y mcp-sqlite <path>` | needsPath | `mcp-sqlite` on npm (1.0.9, 2026-04) |
| Docker | Dev | `uvx mcp-server-docker` | none; summary says "Needs Docker running" | `mcp-server-docker` (0.3.0, 2026-08). Docker's own `docker mcp` gateway needs a CLI plugin most installs lack |
| Sentry | Dev | `npx -y mcp-remote https://mcp.sentry.dev/mcp` | none (OAuth in browser) | Sentry's hosted server |
| Chrome DevTools | Dev | `npx -y chrome-devtools-mcp@latest` | none | Google's official package (1.17.0, 2026-12) |
| Brave Search | Web | `npx -y @brave/brave-search-mcp-server` | needsKey `BRAVE_API_KEY` | Brave's official package (2.2.0, 2026-11) |

Postgres defaults to restricted (read-only) mode: a model with write access to
a production database is one tool call away from a bad day. The summary says
how to switch it.

Brave's summary notes that Modelo already has built-in web search (Firecrawl),
so nobody adds it by accident thinking it's the only option.

**Notion** switches from the raw `OPENAPI_MCP_HEADERS` JSON to `NOTION_TOKEN`,
which its README now recommends. Configs already saved keep whatever they
have.

### `catalogID` on configs

```swift
struct MCPServerConfig {
    ...
    /// The catalog or registry entry this server was added from, if any.
    var catalogID: String?
}
```

Optional, so existing saved JSON decodes unchanged (synthesized `Codable`
uses `decodeIfPresent` for optionals). `makeConfig` sets it. It lets the rest
of this spec:

- dedup discovery by id instead of exact command + args (D);
- look up the entry's setup needs (which argument is the path) after the
  server is added (C);
- show a small "Catalog" / "Registry" / "Custom" tag on each row.

### Stale comment

Rewrite the `MCPSetup` doc comment: configs have had `env` since env support
landed, and the setup case now drives which inputs the row shows.

### Tests

- Every bundled entry has a unique id and non-empty command.
- `makeConfig` sets `catalogID`, and pre-seeds `needsKey` env names.
- Pills come out in `MCPCategory.allCases` order, skipping empty categories.
- A config saved before this change (no `catalogID`) still decodes.

---

## PR B — Secrets to the Keychain

### Invariant

**No MCP env value is written to UserDefaults.** Env *names* stay in the
config (they're what the row renders fields for); *values* live in the
Keychain via the existing `KeychainStore`.

Every env value goes to the Keychain, not just ones that look like keys. Some
are paths (`GDRIVE_OAUTH_PATH`), but guessing which are secret is how a token
ends up in a plist.

### Storage

- Account name: `mcp.<config UUID>.<ENV_NAME>`.
- In memory, `MCPServerConfig.env` keeps holding real values, so `MCPClient`
  (which reads `config.env` at launch) doesn't change.
- `saveAll` encodes each config with every env value blanked, and writes
  non-empty values to the Keychain (`set(nil)` for emptied ones).
- `loadAll` decodes, then fills each value from `KeychainStore.get`.
- `removeConfig` deletes that config's accounts. Renaming or removing a
  variable in the row deletes its old account.
- `KeychainStore.appAccounts` gains the MCP accounts, so launch-time
  `preload` covers them and `loadAll`'s reads hit the cache.

`MCPServerManager.configs` is initialized at property declaration, before any
preload runs. `get` falls back to an inline read on a cache miss, so this is
correct, just one synchronous Keychain read per value on first load. If that
shows up as launch jank, move the first `loadAll` behind the preload in
`ModeloApp.startMonitoring()`.

### Migration

On first load after the upgrade, a config whose saved JSON has a non-empty env
value is in the old format:

1. Write each such value to the Keychain.
2. Wait for the write (`KeychainStore` queues writes; add a variant that
   reports success, or read back after `waitForPendingWrites`).
3. Only after every value is confirmed, re-save the config blanked.

If a Keychain write fails, leave that config's values in UserDefaults, log
it, and retry on next launch. Losing someone's GitHub token to a failed
migration is worse than leaving it where it was for one more launch.

### Unsigned Debug builds

Debug builds run with `CODE_SIGNING_ALLOWED=NO`, where the Keychain behaves
like the legacy login keychain (see `Modelo.entitlements`). The existing
tests already handle this for server tokens; the new tests use the same
setup and teardown as `KeychainStoreTests`.

### Tests

- Save → UserDefaults JSON has no env values; Keychain has them.
- Load fills values back.
- Old-format JSON migrates, and is re-saved blanked only after the writes.
- Remove deletes the accounts; clearing a value deletes its account.

---

## PR C — Input

### Env variables on any server

Today the row renders env fields only when `config.env` is non-empty, and
there's no way to add one. So a manually added server can't get an API key at
all.

- Always show an **Environment** group. Each variable is a name + value row
  (`EnvKeyField`, value secure by default with the existing reveal toggle).
- **+ Add variable** appends an empty name/value row; a trash button removes
  one.
- Names from the server's catalog entry (`needsKey`, via `catalogID`) are
  **required**: the name isn't editable or removable, and an empty value
  shows a "Required" hint.
- Commit on blur/submit, as now, never per keystroke (each commit relaunches
  the process).
- Validate names: `^[A-Za-z_][A-Za-z0-9_]*$`, else an inline error and no
  commit.

### Test connection

A **Test** button in the row header, next to the status LED, enabled whenever
the command field isn't empty, whether or not the server is enabled.

- Runs the row's **current, uncommitted** field values, so you can test before
  saving or enabling.
- Starts a throwaway `MCPClient`, runs the handshake, reads `tools/list`,
  disconnects. The manager's running client for that server isn't touched.
- Shows, inline under the fields: "Connected · 12 tools: read_file,
  write_file, …" (first few names) or the error text plus the last few lines
  of the server's stderr. Stderr is the useful part when `npx` can't find a
  package; today it's drained and dropped.
- While it runs: a spinner and **Cancel** (kills the process).

The handshake deadline is 15 s (`MCPClient.connect`). That is too short for a
first `npx` run that downloads a package, and for any `mcp-remote` server whose
first connect waits on a browser OAuth login. Make the deadline a parameter:

```swift
func connect(handshakeTimeout: Duration = .seconds(15)) async throws
```

Test uses 120 s and says so ("First run can take a while: it may download the
server, or open your browser to sign in"). **To check during implementation:**
whether the bundled Linear/Slack/HubSpot entries already fail their first
connect at 15 s because of the OAuth wait. If they do, normal launches of
`mcp-remote` configs should get the longer deadline too.

### Path picker and validation

For a server whose catalog entry is `needsPath`, add a **Choose…** button
beside Arguments that opens an `NSOpenPanel` (folders for Filesystem and Git,
files for SQLite) and replaces the path argument. Modelo isn't sandboxed
(`Modelo.entitlements`), so no security-scoped bookmark is needed.

Which argument is the path: `MCPSetup.needsPath` gains an associated value,

```swift
case needsPath(argIndex: Int, kind: PathKind)   // PathKind: .folder / .file
```

and the row looks the entry up through `catalogID`. If that argument doesn't
exist on disk, show "Path not found" under the field (checked on commit, not
per keystroke).

Custom servers get no picker: there's no way to know which argument is a path.

### Small items

- **Copy command line:** a context-menu item on the row, copying
  `command` + `MCPArguments.join(arguments)`, with env as `NAME=…` prefixes
  but **values masked**.
- **Source tag:** "Catalog" / "Registry" / "Custom" beside the name, from
  `catalogID`.

### Tests

- Env name validation.
- Required names from `needsKey` can't be removed.
- `connect(handshakeTimeout:)` times out on a server that never answers
  (a `cat` subprocess works as a silent fake).
- Test result formatting: tool-count line, error + stderr tail.
- Path validation reports a missing path.
- Copied command line masks env values.

---

## PR D — Discovery

### Remote-only registry hits

`MCPRegistrySearch.entry(for:)` returns nil for any server without a stdio
npm or PyPI package, so remote-only servers never show. The registry
describes those in a `remotes` array (`type`: `streamable-http` or `sse`,
plus `url` and optional `headers`).

- Decode `remotes`. When there's no launchable package but there's a remote,
  make an entry: `npx -y mcp-remote <url>`, with `isRemote = true`.
- Prefer a stdio package when both exist: no OAuth round trip, no extra
  dependency.
- If the remote declares **required headers** (API-key auth rather than
  OAuth), show the hit but disable Add, with a hint: "Needs a header
  (`Authorization`): add it by hand." `mcp-remote --header` with env
  substitution can handle this, but it's version-sensitive and out of scope
  for the first cut.
- The row shows a "Remote · signs in via browser" tag, like the summaries on
  the bundled remote entries.

### Paste a JSON config

A **Paste config** button beside "Add MCP Server". It opens a sheet with a
text editor, pre-filled from the clipboard when the clipboard looks like
JSON, and an **Add** button.

Accepted shapes, in the order tried:

1. `{"mcpServers": {"name": {...}, ...}}`: the Claude Desktop format most
   READMEs use. Adds every server.
2. `{"servers": {"name": {...}}}`: the VS Code format.
3. `{"name": {...}}`: a single named server.
4. `{...}`: a bare server, named from its package (last component of the
   first non-flag argument) or "Imported server".

A server object is either stdio (`command`, `args`, `env`) or remote (`url`,
or `type: "http"/"sse"` with `url`). Remote ones become `mcp-remote` configs,
as above; a remote with `headers` adds them as `--header` arguments and is
flagged for review.

Placeholder env values from READMEs (`"<YOUR_TOKEN>"`, `"YOUR_API_KEY"`,
`"${GITHUB_TOKEN}"`, `"xxx"`) import as **empty**, so the row shows them as
required instead of launching with a fake key.

Every imported server is added **disabled**, and the sheet shows what it
parsed (name, command line, env names) before Add. Errors point at the
problem: "Expected an object with `command` or `url`", not a raw decoder
message.

The parser is a pure function (`MCPConfigImport.parse(_ json: String) ->
Result<[MCPServerConfig], ImportError>`), so all of the above is unit-tested
without UI.

### Dedup by id

Discovery hides installed servers by exact command + args today, so changing
one argument (a path) makes the catalog entry reappear as "not installed".
Match on `catalogID` first, falling back to command + args for configs saved
before PR A.

Registry hits that duplicate a bundled entry are still matched by command +
args (the registry and the catalog don't share ids).

### Tests

- Registry decoding: stdio-only, remote-only, both (stdio wins),
  remote with required headers (not addable), sparse records.
- Import: all four shapes, remote servers, placeholder values, bad JSON,
  wrong types.
- Dedup: a Filesystem config with a changed path still hides the catalog
  entry.

---

## Out of scope

- Native HTTP/SSE transport in `MCPClient`. `mcp-remote` covers remote servers
  for now; a native transport would remove the Node dependency for them and is
  worth its own issue.
- Header-auth remote servers from discovery (see PR D).
- Clay, Canva, and other business connectors.
- Editing the args as a per-argument list. The quote-aware single field
  (already shipped) is enough.
- Per-project MCP servers (that's #78's territory).

## Verification for each PR

- Full `ModeloTests` suite and a green Debug build.
- In the running app, signed (`./scripts/install.sh`) for PR B and C, since
  unsigned Debug builds don't exercise the real Keychain path:
  - A: pills in the new order; each new entry added and connected.
  - B: an existing server with a token survives the upgrade;
    `defaults read` on the app shows no env values afterwards.
  - C: a manual server with an added variable connects; Test reports tools and
    errors; Cancel kills the process (`ps`); the picker fills the path.
  - D: a remote-only registry hit installs and signs in; a README
    `mcpServers` snippet imports.
