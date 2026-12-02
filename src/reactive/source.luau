local graph = require("./graph")
local types = require("./types")

local push_dependency = graph.push_dependency
local update_source_node = graph.update_source_node

local function source<T>(initial_value: T): types.Source<T>
	graph.set_group(graph.new_group("source"))
	local node = graph.create_source_node(initial_value)
	graph.clear_group()

	-- This uses varargs so we can tell the difference between f(), f(nil), and f(value)
	return function(...: T): T
		if select("#", ...) == 0 then
			-- dependency, returning the value
			push_dependency(node)
			return node.cached_value
		end

		-- setting the source node
		local value = ...
		update_source_node(node, value)
		return value
	end :: types.Source<T>
end

return source :: (<T>(value: T) -> types.Source<T>) & (<T>() -> types.Source<T>)
