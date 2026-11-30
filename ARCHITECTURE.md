# My Little Aperture — Architecture

Phase 1: technical foundation. This document describes what exists, why it is
shaped this way, and how to extend it. It deliberately does **not** describe
terrain generation, civilizations, creatures, tribulations or trading — none of
those are implemented yet.

---

## 1. Folder structure

```
my-little-aperture/
├── default.project.json          Rojo DataModel tree
├── stylua.toml                   formatter config (tabs, 120 cols)
├── ARCHITECTURE.md               this file
├── README.md                     quickstart
└── src/
    ├── shared/                   -> ReplicatedStorage.Shared
    │   ├── Config.luau           frozen tunables (no logic)
    │   ├── Constants.luau        rank ladder + capacity formula
    │   ├── Types.luau            all serialisable + network types
    │   ├── Utilities.luau        pure helpers
    │   └── Net.luau              the remote contract
    ├── server/                   -> ServerScriptService.Server
    │   ├── Bootstrap.server.luau the only entry point
    │   ├── Infrastructure/
    │   │   ├── Logger.luau
    │   │   ├── Validation.luau
    │   │   ├── RateLimiter.luau
    │   │   ├── ServiceRegistry.luau
    │   │   └── Persistence/
    │   │       ├── init.luau           adapter factory
    │   │       ├── ProfileSchema.luau  defaults, repair, migrations
    │   │       ├── DataStoreAdapter.luau
    │   │       └── MockAdapter.luau
    │   ├── Services/
    │   │   ├── DataService.luau
    │   │   ├── PlayerService.luau
    │   │   ├── ApertureService.luau
    │   │   ├── ResourceService.luau
    │   │   ├── ProgressionService.luau
    │   │   ├── QuestService.luau
    │   │   ├── EconomyService.luau
    │   │   ├── WorldService.luau
    │   │   ├── NetworkingService.luau
    │   │   └── DebugService.luau       Studio only
    │   └── Tests/
    │       └── TestRunner.server.luau  Studio only
    └── client/                   -> StarterPlayer.StarterPlayerScripts.Client
        ├── Main.client.luau
        └── Controllers/
            ├── ProfileController.luau
            └── UIController.luau
```

`ServerStorage.Assets` (`Terrain`, `Buildings`, `Creatures`, `Species`) and
`StarterGui.GameInterface` are declared in `default.project.json` and appear in
Explorer, so the UI shell is authored as real Instances rather than built by a
script.

---

## 2. Service responsibilities

| Service | Owns | Depends on | Must never |
|---|---|---|---|
| `DataService` | persistence, session locks, autosave, shutdown saves | — | know about UI, remotes or gameplay rules |
| `PlayerService` | join/leave, load orchestration, playtime accrual | DataService | talk to DataStore directly |
| `ApertureService` | capacity, grade/rank application, aperture summary | — | generate terrain |
| `ResourceService` | resource points and their capacity accounting | ApertureService | invent capacity numbers |
| `ProgressionService` | experience, levels, rank advancement | ApertureService | set rank without resyncing capacity |
| `QuestService` | quest state machine | — | decide completion from client claims |
| `EconomyService` | currency balances and their statistics | — | be bypassed for a balance change |
| `WorldService` | world projection + future builder hooks | ApertureService | create world geometry today |
| `NetworkingService` | remotes, rate limiting, validation, projection | DataService, PlayerService, WorldService | return raw profiles |
| `DebugService` | Studio diagnostics | DataService, NetworkingService, EconomyService | exist in a live server |

### Lifecycle

`Bootstrap` registers services, then `ServiceRegistry` topologically sorts them by
`Dependencies` and calls `Init(registry)` then `Start()` on each in order. `Stop()`
runs in reverse.

Two rules keep this honest:

- **Services never `require` another service module.** They resolve each other at
  runtime with `registry:Get("Name")`. Import cycles are therefore impossible.
- **A dependency cycle fails at startup**, loudly, rather than producing a `nil`
  somewhere later.

`Bootstrap` refuses to run a half-initialised graph: if any `Init`/`Start` throws,
startup aborts instead of continuing with a broken service.

---

## 3. Data schema

Persisted at key `Player_<UserId>`, wrapped in a lock envelope:

```lua
{
  data = Profile,
  lock = { owner = "<server session guid>", at = <unix time> } | nil,
}
```

### Profile

```lua
{
  DataVersion = 1,
  Player        = { UserId, DisplayName, CreatedAt, LastSeenAt, SessionCount },
  Currency      = { SpiritStones },
  Progression   = { Level, Experience, TotalExperience, RankUpCount },
  Aperture      = {
    Rank, Grade, Capacity, UsedCapacity,
    ElementalComposition, InnateCharacteristic,
    Regions, ResourcePoints, Population, Creatures, WorldHistory,
  },
  Quests        = { Active = {...}, Completed = {...} },
  Inventory     = { Items = {...}, Capacity },
  Achievements  = { Unlocked = {...} },
  Statistics    = { PlayTimeSeconds, SessionCount, CurrencyEarned,
                    CurrencySpent, WorldDaysElapsed },
}
```

### Defaults for a new player

| Field | Value | Why |
|---|---|---|
| `Aperture.Rank` | `Mortal` | lowest of the eight ranks |
| `Aperture.Grade` | `Unformed` | placeholder; the generation phase assigns a real grade |
| `Aperture.Capacity` | `10` | `Constants.CapacityFor("Mortal", "Unformed")` |
| `Currency.SpiritStones` | `100` | `Config.Economy.StartingSpiritStones` |
| `Regions` / `Creatures` / `Population` | empty | **the Blessed Land is not generated in this phase** |

`Aperture.Rank` is the single source of truth for rank. `Progression` holds levels
and experience only — it does not duplicate the rank.

### Capacity is derived, never stored from the client

`Constants.CapacityFor(rank, grade)` is the only formula:
`BASE_CAPACITY_BY_RANK[tier] * GRADE_MULTIPLIER[grade]`. `ApertureService`
recomputes and clamps `UsedCapacity` whenever rank or grade changes.

### Versioning and migration

`ProfileSchema.CURRENT_VERSION` is the schema version and must equal
`Config.Game.SchemaVersion` (asserted by the test suite). `MIGRATIONS` is keyed by
the version being migrated *from*; `migrate()` walks the chain in memory before
the next save. `repair()` then fills missing fields and clamps nonsense without
inventing progress. A record claiming a *newer* version than the build knows is
normalised down rather than "migrated" backwards.

---

## 4. Persistence flow

```
PlayerAdded
  └─ PlayerService.onPlayerAdded
       └─ DataService.LoadPlayer
            └─ adapter:LoadWithRetry           (up to 4 attempts, jittered backoff)
                 └─ UpdateAsync: claim {owner, at} if unlocked or lease expired
            ├─ success + claimed + no data  -> createDefault, mark dirty
            ├─ success + claimed + data     -> migrate -> repair
            ├─ success + NOT claimed        -> duplicate session -> kick
            └─ failure                      -> mark loadFailed -> kick, saves blocked
```

```
Mutation (any service)
  └─ DataService.MarkDirty(player)     cheap, no network
       └─ autosave every 120 s  |  explicit RequestSave (5 s debounce)
            └─ adapter:SaveWithLock
                 └─ UpdateAsync: only writes if lock.owner == this session
```

```
PlayerRemoving                          game:BindToClose
  ├─ accrue playtime (before any yield)   ├─ save every in-memory session
  ├─ fire released callbacks              └─ wait up to 25 s
  └─ SavePlayer(release = true) -> clears the lock
```

### The four safety rules

1. **A failed load never becomes a new profile.** `loadFailed` blocks every save
   for that session, so defaults can never overwrite real progress.
2. **A save only applies while this session owns the lock.** Ownership is checked
   *inside* the `UpdateAsync` callback, so the check-and-write is atomic per
   request.
3. **Saves are coalesced.** Nothing writes on every value change; dirty flags plus
   a timer, plus an explicit debounced save.
4. **`UpdateAsync` callbacks never yield and never have side effects.** Rewards,
   remote fires and counters happen after the call returns, because Roblox may
   re-run the callback.

### Mock adapter

In Studio, `Persistence.create` returns `MockAdapter` (in-memory) whenever
`Config.Persistence.UseMockInStudio` is true. It implements the *same* lock
semantics as `DataStoreAdapter`, so the duplicate-session, rejoin, expiry and
migration tests exercise real code paths. Even with the mock disabled, the store
name is suffixed `_studio`, so a Studio session cannot touch live keys.

---

## 5. Remote communication

Only three remotes exist, because only three are needed:

| Remote | Class | Direction | Purpose |
|---|---|---|---|
| `ClientReady` | RemoteEvent | client → server | "my handlers are connected, push when ready" |
| `GetProfile` | RemoteFunction | client → server | bounded query returning `ProfileView` |
| `ProfileUpdated` | RemoteEvent | server → client | push a new `ProfileView` |

Every reply uses one envelope:

```lua
{ ok = true,  code = "OK",       data = ProfileView }
{ ok = false, code = "RateLimited", message = "Too many requests." }
```

Codes are a stable contract (`Validation.Codes`); the client may localise on them
and the tests assert on them.

### Handler order (always this order)

1. **Rate limit** — token bucket, per player, per remote. Cheap; runs before any work.
2. **Validate payload** — type, shape, `hasNoInstances`, bounded string length.
3. **Check session** — is the profile actually loaded?
4. **Project and return** — never the raw profile.

### What the client can never determine

Currency balances, land ownership, resource quantities, marketplace prices, grade
or rank, quest completion, creature ownership. `ProfileView` is a read-only
projection: it has no inventory, no quest ids, no elemental weights and no world
history. `EconomyService` is the only code that mutates a balance, and it is not
reachable from a remote.

---

## 6. Adding a new gameplay service

1. **Create** `src/server/Services/YourService.luau`:

```lua
--!strict
local YourService = {}
YourService.Name = "YourService"
YourService.Dependencies = { "DataService" }  -- only what you truly need

function YourService.Init(registry: any)
	YourService._logger = registry:GetLogger():Child("YourService")
	YourService._data = registry:Get("DataService")
end

function YourService.Start() end
function YourService.Stop() end

return YourService
```

2. **Register** it in `SERVICE_ORDER` in `Bootstrap.server.luau`. That list is the
   only place that enumerates services.
3. **Never `require` another service module.** Use `registry:Get(...)` in `Init`.
4. **Mutate through your own service only.** If you change the profile, call
   `DataService.MarkDirty(player)` afterwards.
5. **If it needs a remote**, add one definition to `Net.Remotes`, then a handler in
   `NetworkingService.Start` that follows the order in §5. Return a projection, not
   the profile.
6. **Extend the schema rather than mutating it in place**: bump
   `ProfileSchema.CURRENT_VERSION` and `Config.Game.SchemaVersion` together, and add
   a `MIGRATIONS[oldVersion]` step. Never edit a field's meaning without a migration.
7. **Add tests** to `TestRunner.server.luau`.

---

## 7. Testing changes

### The suite

`src/server/Tests/TestRunner.server.luau` runs automatically in Studio and prints
`TESTS: n passed, n failed`. It covers the nine required scenarios:

1. new player initialisation
2. existing player loading
3. saving and rejoining
4. failed DataStore requests
5. duplicate session attempts
6. player disconnects
7. data version migration
8. invalid remote requests
9. mock persistence

plus capacity/progression invariants.

It exits immediately when `RunService:IsStudio()` is false, and it only ever
touches `MockAdapter`, so it cannot write to live keys.

### Running it

```
rojo serve default.project.json        # then connect the Rojo plugin in Studio
```

or build a place and open it:

```
rojo build default.project.json -o MyLittleAperture.rbxlx
```

Press **Play** and read the Output window.

### Verifying persistence for real

The mock adapter never exercises `DataStoreAdapter`. To test real persistence:

1. Use a **separate test place** (never the live one).
2. Enable *Experience Settings → Security → Studio Access to API Services*.
3. Join, change a value, leave, rejoin, and confirm it survived.
4. Confirm the lock released by checking a second session can claim the key.

Rate-limit behaviour needs Team Create, not Studio Run.

### Static checks

```
stylua --check src                     # parse + formatting
rojo build default.project.json -o out.rbxlx
```

---

## 8. Known limitations in this phase

- No Blessed Land is generated: `WorldService.HasBuilder()` is false and every
  profile reports `IsGenerated = false`. The UI says so explicitly rather than
  showing an empty world.
- `WorldService.Build` is a hook with no registered builder; it will be the single
  entry point for terrain generation.
- No quest catalogue, no species, no creatures, no tribulations, no marketplace —
  the services own the *state machines and invariants* those systems will use.
- `BindToClose` waits up to 25 s of the 30 s budget; a server with a very large
  player count may not finish every save.
