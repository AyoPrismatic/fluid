--!nocheck
-- A/B bench, medians: BASE=<directory with another copy of src> vs src. From the repo root:
-- `BASE=<dir> lune run test/benches/review_bench [case filter]` (DEV=1: development mode). Instances are
-- fakes, so the shares are those of the Luau side.

local process = require("@lune/process")
local H = require("../harness")
H.reflect()
H.env.server, H.env.client = false, true

local function load(dir)
	H.globals._G = { __DEV__ = process.env.DEV ~= nil }
	local fluid = H.require(H.tree(dir, "fluid", H.services.ReplicatedStorage))
	return { fluid = fluid, step = fluid.provide_scheduler() }
end
local base, now = load(process.env.BASE or "src"), load("src")
local function none() end
local function rooted(setup)
	return function(impl)
		local state
		impl.fluid.root(function()
			state = setup(impl.fluid)
		end)
		return state
	end
end

local function fanout(effects, writes)
	return {
		`1 source, {effects} effects, {writes} writes`,
		rooted(function(fluid)
			local source = fluid.source(0)
			for _ = 1, effects do
				fluid.effect(function()
					source()
				end)
			end
			return source
		end),
		function(_, source)
			for i = 1, writes do
				source(i)
			end
		end,
	}
end

H.bench(base, now, {
	{
		"read a source x100000",
		function(impl)
			return impl.fluid.source(1)
		end,
		function(_, source)
			for _ = 1, 100000 do
				source()
			end
		end,
	},
	{
		"write a source nobody reads x50000",
		function(impl)
			return impl.fluid.source(0)
		end,
		function(_, source)
			for i = 1, 50000 do
				source(i)
			end
		end,
	},
	fanout(100, 200),
	fanout(1000, 20),
	{
		"derive chain of 50, 200 writes",
		rooted(function(fluid)
			local source = fluid.source(0)
			local last = source
			for _ = 1, 50 do
				local previous = last
				last = fluid.derive(function()
					return previous() + 1
				end)
			end
			fluid.effect(function()
				last()
			end)
			return source
		end),
		function(_, source)
			for i = 1, 200 do
				source(i)
			end
		end,
	},
	{
		"read a clean derive x50000",
		rooted(function(fluid)
			local source = fluid.source(0)
			local derived = fluid.derive(function()
				return source()
			end)
			derived()
			return derived
		end),
		function(_, derived)
			for _ = 1, 50000 do
				derived()
			end
		end,
	},
	{
		"create and destroy 500 frames with 8 properties",
		none,
		function(impl)
			local fluid = impl.fluid
			local text = fluid.source("a")
			fluid.root(function()
				for i = 1, 500 do
					fluid.create("TextLabel")({
						Name = "Label",
						Text = text,
						Visible = true,
						ZIndex = i,
						LayoutOrder = i,
						BackgroundTransparency = 1,
						TextSize = 12,
						MouseEnter = none,
						fluid.create("Frame")({ Name = "Child" }),
					})
				end
			end)()
		end,
	},
	{
		"200 springs, 60 frames",
		rooted(function(fluid)
			local goal = fluid.source(0)
			for _ = 1, 200 do
				local value = fluid.spring(goal, 5, 0.8)
				fluid.effect(function()
					value()
				end)
			end
			goal(100)
			return goal
		end),
		function(impl)
			for _ = 1, 60 do
				impl.step(1 / 60)
			end
			for _ = 1, 10 do
				impl.step(10)
			end
		end,
	},
	{
		"for_values: shift 100 values x50",
		rooted(function(fluid)
			local list = {}
			for i = 1, 100 do
				list[i] = `v{i}`
			end
			local input = fluid.source(list)
			local out = fluid.for_values(input, function(value)
				return value
			end)
			out()
			return { input = input, out = out, list = list }
		end),
		function(_, state)
			for _ = 1, 50 do
				table.insert(state.list, 1, (table.remove(state.list)))
				state.input(state.list)
				state.out()
			end
		end,
	},
}, 11)
