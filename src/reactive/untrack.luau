local graph = require("./graph")
local result = require("../result")

local function untrack<T>(source: () -> T): T
	local scope = graph.get_scope()
	if (not scope) or (scope and not scope.effect) then
		return source()
	end

	local previous = scope.untracked
	scope.untracked = true

	local ok, value = xpcall(source, result.keep_trace)

	scope.untracked = previous

	if not ok then
		error(value, 0)
	end

	return value
end

return untrack
