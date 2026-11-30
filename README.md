# My Little Aperture

A world-cultivation simulator for Roblox. Every player owns a Blessed Land.

**Phase 1 status: technical foundation only.** There is no terrain generation, no
civilizations, no creatures, no tribulations and no trading yet. What exists is a
stable, server-authoritative backbone those systems will plug into.

See [ARCHITECTURE.md](ARCHITECTURE.md) for the full design.

## Layout

```
default.project.json    Rojo project (DataModel tree)
src/shared/             Config, Constants, Types, Utilities, Net  -> ReplicatedStorage.Shared
src/server/             Bootstrap + Services + Infrastructure      -> ServerScriptService.Server
src/client/             Main + Controllers                         -> StarterPlayerScripts.Client
```

## Sync workflow

1. `rojo serve default.project.json` (port 34872).
2. Open a place in Roblox Studio.
3. Plugins → Rojo → Connect (localhost:34872).
4. Edit files here; Studio updates live.

`rojo plugin install` has already been run, so the plugin is present at
`%LOCALAPPDATA%\Roblox\Plugins\RojoManagedPlugin.rbxm`.

Sync is one-way: files here push into Studio. Edits made inside Studio are not
written back, so the repo stays the source of truth.

### Building

Use `.rbxlx`, not `.rbxl` — the Rojo 7.7.1 Windows binary writes a malformed tail
to `.rbxl` and Studio refuses to open it with `iostream stream error`:

```
rojo build default.project.json -o MyLittleAperture.rbxlx
```

## Data safety in Studio

Studio runs against an **in-memory mock adapter** by default
(`Config.Persistence.UseMockInStudio = true`). A test session cannot write to live
player records. Even if you disable the mock, the store name is suffixed
`_studio`, so the keys are still separate.

To exercise the real DataStore you must use a separate test place with *Studio
Access to API Services* enabled, and set `UseMockInStudio = false`.

## Tests

In Studio, press **Play** and read Output. The suite prints
`TESTS: n passed, n failed`. It is Studio-only and mock-only by construction.

## Static checks

```
stylua --check src
rojo build default.project.json -o out.rbxlx
```
