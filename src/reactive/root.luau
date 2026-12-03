local graph = require("./graph")
local types = require("./types")

local refs: { [graph.Node<any>]: true? } = {}

local function root<T...>(fn: (destroy: types.Cleanup) -> T...): (types.Cleanup, T...)
	graph.set_group(graph.new_group("root"))
	local parent = graph.get_scope()
	local node = graph.create_stable_node(parent)

	-- prevent gc of root node, a parent does that itself
	if not parent then
		refs[node] = true
	end

	local destroyed = false
	local function destroy()
		assert(not destroyed, "root already destroyed")

		destroyed = true
		refs[node] = nil

		graph.destroy(node)
	end

	local results: any = { n = 0 }

	local result = graph.run_as(node, function(destroy)
		results = table.pack(fn(destroy))
		return nil
	end, destroy)

	if destroyed then -- by fn, which may have created more since
		graph.destroy(node)
	elseif not result.success then
		destroy()
	end

	if not result.success then
		error(result)
	end
	graph.clear_group()

	-- a cast around unpack() would cut it to one value
	return destroy, table.unpack(results, 1, results.n)
end

return root
