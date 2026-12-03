local graph = require("../reactive/graph")
local logging = require("../logging")
local no_yield = require("./no_yield")
local scheduler = require("../scheduler")

local dev_mode = _G.__DEV__ == true

local function interval<T>(func: (dt: number) -> T, hz: number?, offset: number?): () -> T
	local scope = graph.assert_stable_parent()

	graph.set_group(graph.new_group("interval"))

	local initial_value
	if dev_mode then
		initial_value = no_yield(func, 0)
	else
		initial_value = func(0)
	end
	local node = graph.create_source_node(initial_value)
	-- the time since the last call, and since the last period ended
	local passed, since_period = offset and -offset or 0, offset and -offset or 0

	graph.clear_group()

	local function on_render(dt: number)
		if hz ~= nil then
			passed += dt
			since_period += dt
			-- a little less is enough, the frame times don't add up exactly
			if since_period < 1 / hz - 1e-9 then
				return
			end
			dt = passed
			passed = 0
			since_period = math.max(since_period - 1 / hz, 0) % (1 / hz)
		end

		local new_value
		if not dev_mode then
			new_value = func(dt)
		else
			local ok
			ok, new_value = pcall(no_yield, func, dt)
			if not ok then
				logging.warn_suppressed(`interval error: {new_value}`)
				return
			end
		end

		graph.update_source_node(node, new_value)
	end

	local disconnect = scheduler.on_render(on_render)

	graph.push_cleanup(scope, disconnect)

	return function()
		graph.push_dependency(node)
		return node.cached_value
	end
end

return interval
