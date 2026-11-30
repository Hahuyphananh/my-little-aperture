--!strict
-- Service registry: registration, dependency resolution, lifecycle.
--
-- Services declare `Name` and `Dependencies` (a list of service names). The
-- registry topologically sorts them, so a service only ever Starts after the
-- services it depends on. Import cycles between *modules* are impossible because
-- services never `require` each other -- they look each other up at runtime
-- through `registry:Get(name)`.
--
-- A cycle in `Dependencies` is a programming error and fails loudly at startup
-- rather than producing a confusing nil at runtime.

local ServiceRegistry = {}
ServiceRegistry.__index = ServiceRegistry

-- Services are plain modules, not objects: `Init` receives the registry, and
-- `Start`/`Stop` take no arguments. The registry passes itself to `Init` so a
-- service can resolve its dependencies without knowing how they were built.
export type Service = {
	Name: string,
	Dependencies: { string }?,
	Init: ((registry: any) -> ())?,
	Start: (() -> ())?,
	Stop: (() -> ())?,
}

export type Registry = {
	Register: (self: Registry, service: Service) -> (),
	Get: (self: Registry, name: string) -> any,
	GetLogger: (self: Registry) -> any,
	Has: (self: Registry, name: string) -> boolean,
	Resolve: (self: Registry) -> { string },
	Start: (self: Registry) -> (boolean, string?),
	Stop: (self: Registry) -> (),
	GetStatus: (self: Registry) -> { { name: string, state: string } },
}

function ServiceRegistry.new(logger: any): Registry
	local self = setmetatable({
		_logger = logger,
		_services = {} :: { [string]: Service },
		_order = {} :: { string },
		_states = {} :: { [string]: string },
		_resolved = false,
	}, ServiceRegistry)
	return self :: any
end

function ServiceRegistry:Register(service: Service)
	assert(type(service) == "table", "service must be a table")
	assert(type(service.Name) == "string" and #service.Name > 0, "service must declare a Name")
	assert(self._services[service.Name] == nil, string.format("service %q registered twice", service.Name))

	if self._resolved then
		error("cannot register a service after the registry has started", 2)
	end

	self._services[service.Name] = service
	self._states[service.Name] = "Registered"
end

-- Services never construct their own logger; they take the shared one from the
-- registry so every line shares a level and a format.
function ServiceRegistry:GetLogger(): any
	return self._logger
end

function ServiceRegistry:Has(name: string): boolean
	return self._services[name] ~= nil
end

function ServiceRegistry:Get(name: string): any
	local service = self._services[name]
	if service == nil then
		error(string.format("service %q is not registered", name), 2)
	end
	return service
end

-- Depth-first topological sort. Missing dependencies and cycles both raise.
function ServiceRegistry:Resolve(): { string }
	local order = {} :: { string }
	local state = {} :: { [string]: string } -- nil | "visiting" | "done"

	local function visit(name: string, path: { string })
		local current = state[name]
		if current == "done" then
			return
		end
		if current == "visiting" then
			table.insert(path, name)
			error(string.format("circular service dependency: %s", table.concat(path, " -> ")), 0)
		end

		local service = self._services[name]
		if service == nil then
			error(string.format("service %q is declared as a dependency but never registered", name), 0)
		end

		state[name] = "visiting"
		table.insert(path, name)

		for _, dependency in ipairs(service.Dependencies or {}) do
			visit(dependency, path)
		end

		table.remove(path)
		state[name] = "done"
		order[#order + 1] = name
	end

	local names = {}
	for name in pairs(self._services) do
		names[#names + 1] = name
	end
	table.sort(names) -- deterministic order for equal-priority services

	for _, name in ipairs(names) do
		visit(name, {})
	end

	self._order = order
	self._resolved = true
	return order
end

-- Runs Init then Start for every service in dependency order. Returns false and
-- the failing service name if any service throws, so Bootstrap can abort cleanly
-- instead of running a half-initialised server.
function ServiceRegistry:Start(): (boolean, string?)
	if not self._resolved then
		local ok, err = pcall(function()
			self:Resolve()
		end)
		if not ok then
			self._logger:Error("dependency resolution failed: %s", tostring(err))
			return false, "Resolve"
		end
	end

	for _, name in ipairs(self._order) do
		local service = self._services[name]

		if service.Init then
			local ok, err = pcall(service.Init, self)
			if not ok then
				self._states[name] = "Failed"
				self._logger:Error("Init failed for %s: %s", name, tostring(err))
				return false, name
			end
		end

		if service.Start then
			local ok, err = pcall(service.Start)
			if not ok then
				self._states[name] = "Failed"
				self._logger:Error("Start failed for %s: %s", name, tostring(err))
				return false, name
			end
		end

		self._states[name] = "Running"
		self._logger:Debug("service %s running", name)
	end

	return true, nil
end

-- Stops in reverse order so dependents shut down before their dependencies.
function ServiceRegistry:Stop()
	for index = #self._order, 1, -1 do
		local name = self._order[index]
		local service = self._services[name]
		if service and service.Stop and self._states[name] == "Running" then
			local ok, err = pcall(service.Stop)
			if not ok then
				self._logger:Error("Stop failed for %s: %s", name, tostring(err))
			end
			self._states[name] = "Stopped"
		end
	end
end

function ServiceRegistry:GetStatus(): { { name: string, state: string } }
	local rows = {}
	for _, name in ipairs(self._order) do
		rows[#rows + 1] = { name = name, state = self._states[name] or "Unknown" }
	end
	return rows
end

return ServiceRegistry
