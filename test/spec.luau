--!nocheck
-- Fluid spec. Run from the repo root: `lune run test/spec` (optional arg: id filter, DEV=1 turns on
-- `_G.__DEV__`). Instances are fakes with Lune's Roblox reflection database. The upstream suite is
-- separate: `lune run test` (its two failures come from a newer Lune). Results: test/tests.json.

local process = require("@lune/process")
local H = require("./harness")
local test, known, eq, deepEq, throws = H.test, H.known, H.eq, H.deepEq, H.throws
local task = H.task

local roblox = H.reflect()
local UDim2, Color3, Vector2 = roblox.UDim2, roblox.Color3, roblox.Vector2
H.env.server, H.env.client = false, true
H.globals.script = nil

local loaded = H.load("src")
local function load(dev)
	local globals = { __DEV__ = dev }
	H.globals._G = globals
	local node = H.build(loaded, "fluid", H.services.ReplicatedStorage)
	local fluid = H.require(node)
	return fluid, globals
end
local fluid = load(process.env.DEV ~= nil)
local step = fluid.provide_scheduler() -- the spec steps it
local create, source, root = fluid.create, fluid.source, fluid.root

local function scoped(fn)
	return function()
		local destroy = root(fn)
		destroy()
	end
end
local function steps(n, dt)
	for _ = 1, n do
		step(dt or 1 / 60)
	end
	task.wait()
end

-- Graph -----------------------------------------------------------------------------------

test("source/read-write", function()
	local s = source(1)
	eq(s(), 1)
	eq(s(2), 2)
	eq(s(), 2)
	s(nil)
	eq(s(), nil)
end)

test("effect/runs-and-cleans-up", function()
	local s, log = source(1), {}
	local destroy = root(function()
		fluid.effect(function()
			local value = s()
			table.insert(log, value)
			fluid.cleanup(function()
				table.insert(log, -value)
			end)
		end)
	end)
	s(2)
	s(2)
	destroy()
	s(3)
	deepEq(log, { 1, -1, 2, -2 })
end)

test("derive/lazy-and-cached", scoped(function()
	local s, runs = source(2), 0
	local double = fluid.derive(function()
		runs += 1
		return s() * 2
	end)
	eq(runs, 0)
	eq(double(), 4)
	eq(double(), 4)
	eq(runs, 1)
	s(3)
	eq(runs, 1)
	eq(double(), 6)
	local seen = {}
	fluid.effect(function()
		table.insert(seen, double())
	end)
	s(4)
	deepEq(seen, { 6, 8 })
end))

test("deferred/runs-on-step", scoped(function()
	local s, seen = source(1), {}
	fluid.deferred(function()
		table.insert(seen, s())
	end)
	s(2)
	s(3)
	deepEq(seen, { 1 })
	step(0)
	deepEq(seen, { 1, 3 })
end))

test("untrack-and-read", scoped(function()
	local a, b, runs = source(1), source(1), 0
	fluid.effect(function()
		runs += 1
		a()
		fluid.untrack(b)
		fluid.read(b)
	end)
	a(2)
	eq(runs, 2)
	b(2)
	eq(runs, 3)
	eq(fluid.read(5), 5)
end))

test("root/returns-and-errors", function()
	local destroy, a = root(function()
		return 1
	end)
	eq(a, 1)
	destroy()
	throws(destroy, "root already destroyed")
	throws(function()
		root(function()
			error("boom")
		end)
	end)
	throws(function()
		fluid.effect(function() end)
	end, "parent scope")
end)

test("show-and-switch", scoped(function()
	local on, key = source(false), source("a")
	local shown = fluid.show(on, function()
		return "yes"
	end, "no")
	eq(shown(), "no")
	on(true)
	eq(shown(), "yes")
	local switched = fluid.switch(key)({ a = 1, b = function()
		return 2
	end })
	eq(switched(), 1)
	key("b")
	eq(switched(), 2)
	key("c")
	eq(switched(), nil)
end))

test("switch-delay", scoped(function()
	local key, log = source("a"), {}
	local values = fluid.switch_delay(key)({
		a = function(active)
			fluid.effect(function()
				table.insert(log, `a {active()}`)
			end)
			return "A", 1
		end,
		b = function()
			return "B"
		end,
	})
	deepEq(values(), { "A" })
	key("b")
	local now = values()
	table.sort(now)
	deepEq(now, { "A", "B" })
	task.wait(1.1)
	deepEq(values(), { "B" })
	deepEq(log, { "a true", "a false" })
end))

local function sorted(list)
	table.sort(list)
	return list
end

test("for-keys", scoped(function()
	local input, made, gone = source({ a = 1, b = 2 }), 0, {}
	local out = fluid.for_keys(input, function(value, key)
		made += 1
		fluid.cleanup(function()
			table.insert(gone, key)
		end)
		return key
	end)
	deepEq(sorted(out()), { "a", "b" })
	input({ b = 3, c = 4 })
	deepEq(sorted(out()), { "b", "c" })
	eq(made, 3)
	deepEq(gone, { "a" })
end))

test("for-values", scoped(function()
	local input, made, gone = source({ "a", "b" }), 0, {}
	local out = fluid.for_values(input, function(value, key)
		made += 1
		fluid.cleanup(function()
			table.insert(gone, value)
		end)
		return value
	end)
	deepEq(sorted(out()), { "a", "b" })
	input({ "b", "c" })
	deepEq(sorted(out()), { "b", "c" })
	eq(made, 3)
	deepEq(gone, { "a" })
end))

test("interval", scoped(function()
	local n = 0
	local value = fluid.interval(function()
		n += 1
		return n
	end, 10)
	eq(value(), 1)
	for _ = 1, 10 do
		step(0.021)
	end
	eq(value(), 3)
end))

test("async", scoped(function()
	local id = source(1)
	local value, state = fluid.async(function()
		local current = id()
		task.wait(0.5)
		return current * 10
	end)
	eq(value(), nil)
	eq(state(), "busy")
	task.wait(0.6)
	eq(value(), 10)
	eq(state(), "ok")
	id(2)
	step(0)
	eq(state(), "busy")
	task.wait(0.6)
	eq(value(), 20)
end))

-- Instances ---------------------------------------------------------------------------------

test("create/properties-children-events", function()
	local text, items, clicks, actions = source("a"), source({ "x", "y" }), 0, {}
	local destroy, button = root(function()
		return create("TextButton")({
			Name = "Button",
			Text = text,
			Activated = function()
				clicks += 1
			end,
			fluid.action(function(inst)
				table.insert(actions, inst.ClassName)
			end),
			fluid.tags({ "Tagged" }),
			create("Frame")({ Name = "Static" }),
			{ create("Frame")({ Name = "Nested" }), Visible = false },
			fluid.for_values(items, function(name)
				return create("Frame")({ Name = name })
			end),
			fluid.changed("Text", function(value)
				table.insert(actions, value)
			end),
		})
	end)
	step(0)
	task.wait()
	eq(button.Name, "Button")
	eq(button.Text, "a")
	eq(button.Visible, false)
	eq(button:HasTag("Tagged"), true)
	for _, name in { "Static", "Nested", "x", "y" } do
		eq(button:FindFirstChild(name) ~= nil, true, name)
	end
	H.fire(button.Activated)
	eq(clicks, 1)
	text("b")
	eq(button.Text, "b")
	eq(actions[1], "TextButton")
	eq(actions[#actions], "b")
	items({ "y" })
	step(0)
	eq(button:FindFirstChild("x"), nil)
	eq(button:FindFirstChild("y") ~= nil, true)
	destroy()
	text("c")
	eq(button.Text, "b")
	H.fire(button.Activated)
	eq(clicks, 1)
end)

test("mount", function()
	local target = H.instance("ScreenGui", "Screen")
	local destroy = fluid.mount(function()
		return create("Frame")({ Name = "Mounted" })
	end, target)
	step(0)
	task.wait()
	eq(target:FindFirstChild("Mounted") ~= nil, true)
	destroy()
end)

-- Animation -----------------------------------------------------------------------------------

test("lerp", scoped(function()
	local goal = source(0)
	local value = fluid.lerp(goal, 1)
	steps(1)
	goal(10)
	step(0)
	for _ = 1, 5 do
		step(0.1)
	end
	eq(math.abs(value() - 5) < 1e-6, true, tostring(value()))
	for _ = 1, 6 do
		step(0.1)
	end
	eq(value(), 10)
end))

for _, case in { { "under", 0.3 }, { "critical", 1 } } do
	test(`spring/{case[1]}-damped`, scoped(function()
		local goal = source(0)
		local value = fluid.spring(goal, 10, case[2])
		goal(1)
		steps(600)
		eq(value(), 1)
	end))
end

test("spring/types", scoped(function()
	for _, pair in
		{
			{ UDim2.fromOffset(0, 0), UDim2.new(1, 20, 0.5, 5) },
			{ Color3.new(0, 0, 0), Color3.new(1, 0.5, 0.25) },
			{ 0, 5 },
		}
	do
		local goal = source(pair[1])
		local value, control = fluid.spring(goal, 20, 1)
		goal(pair[2])
		steps(300)
		local v, g = value(), pair[2]
		if H.typeof(g) == "Color3" then
			eq(math.abs(v.R - g.R) + math.abs(v.G - g.G) + math.abs(v.B - g.B) < 1e-3, true)
		else
			eq(v, g)
		end
		control({ position = pair[1] })
		steps(300)
	end
end))

-- Bugs ------------------------------------------------------------------------------------------

known("bug/root-returns-all-values", "upstream bug: a type cast cuts the results to one", function()
	local _, a, b, c = root(function()
		return 1, nil, 3
	end)
	deepEq({ a, b == nil, c }, { 1, true, 3 })
end)

known("bug/dev-mode-default", "upstream bug: inverted, the slow mode is on in live games and off in Studio", function()
	local old = H.env.studio
	H.env.studio = false
	local _, live = load(nil)
	H.env.studio = true
	local _, studio = load(nil)
	H.env.studio = old
	deepEq({ live.__DEV__ or false, studio.__DEV__ or false }, { false, true })
end)

known("bug/spring-overdamped", "upstream bug: speed and damping are swapped", scoped(function()
	-- x'' = -speed^2 (x - 1) - 2 damping speed x', small steps as the reference
	local speed, damping = 4, 2
	local goal = source(0)
	local value = fluid.spring(goal, speed, damping)
	goal(1)
	local x, v = 0, 0
	for _ = 1, 30 do
		step(1 / 60)
		for _ = 1, 1000 do
			local a = -speed ^ 2 * (x - 1) - 2 * damping * speed * v
			v += a / 60000
			x += v / 60000
		end
	end
	eq(math.abs(value() - x) < 0.01, true, `{value()} {x}`)
end))

test("spring/passes-the-target-downwards", scoped(function()
	local goal = source(10)
	local value, control = fluid.spring(goal, 5, 0.2)
	steps(1)
	control({ velocity = -50 })
	steps(1)
	local lowest = math.huge
	for _ = 1, 120 do
		step(1 / 60)
		lowest = math.min(lowest, value())
	end
	eq(lowest < 5, true, tostring(lowest))
	control({ position = 10.0005, velocity = -1 })
	step(1 / 60)
	eq(value() < 9.995, true, tostring(value()))
end))

known("bug/spring-sleeps-while-moving-down", "upstream bug: only positive velocities keep a spring awake", scoped(function()
	local goal = source(10)
	local value, control = fluid.spring(goal, 5, 0.2)
	steps(1)
	control({ position = 10.0005, velocity = -0.1 })
	step(1 / 60)
	eq(value() ~= 10 and value() < 10, true, tostring(value()))
end))

known("bug/effect-after-destroy", "upstream bug: a destroyed deferred node still runs", function()
	local s, runs = source(1), 0
	local destroy = root(function()
		fluid.deferred(function()
			s()
			runs += 1
		end)
	end)
	s(2)
	destroy()
	step(0)
	eq(runs, 1)
end)

known("bug/effect-destroyed-by-an-earlier-effect", "upstream bug: it still runs in the same update", function()
	local s, inner, runs = source(1), nil, 0
	local destroy = root(function()
		fluid.effect(function()
			if s() == 2 and inner then
				inner()
				inner = nil
			end
		end)
		inner = root(function()
			fluid.effect(function()
				s()
				runs += 1
			end)
		end)
	end)
	s(2)
	eq(runs, 1)
	destroy()
end)

test("effect/nested-updates", scoped(function()
	local a, b, log = source(1), source(1), {}
	fluid.effect(function()
		table.insert(log, `one {a()}`)
		b(a() * 10)
	end)
	fluid.effect(function()
		table.insert(log, `b {b()}`)
	end)
	fluid.effect(function()
		table.insert(log, `two {a()}`)
	end)
	table.clear(log)
	a(2)
	table.sort(log)
	deepEq(log, { "b 20", "one 2", "two 2" })
end))

known("bug/untrack-error", "upstream bug: an error inside untrack() stops the tracking of the effect for good", scoped(function()
	local s, t, runs = source(1), source(1), 0
	fluid.effect(function()
		runs += 1
		s()
		pcall(fluid.untrack, function()
			error("boom")
		end)
		t()
	end)
	t(2)
	eq(runs, 2)
end))

known("bug/for-keys-false", "upstream bug: a false value counts as removed", scoped(function()
	local input, made = source({ a = false }), 0
	local out = fluid.for_keys(input, function(_, key)
		made += 1
		return key
	end)
	deepEq(out(), { "a" })
	input({ a = false, b = 1 })
	deepEq(sorted(out()), { "a", "b" })
	eq(made, 2)
end))

known("bug/destroyed-animations-stop", "upstream bug: springs and lerps of a destroyed scope stay active", function()
	local goal, updates = source(0), 0
	local destroy, value = root(function()
		return fluid.spring(goal, 1, 1), fluid.lerp(goal, 10)
	end)
	goal(100)
	step(1 / 60)
	destroy()
	local now = value()
	step(1 / 60)
	eq(value(), now)
end)

known("bug/lerp-without-time", "upstream bug: 0 / 0 when the first step takes no time", scoped(function()
	local goal = source(0)
	local value = fluid.lerp(goal, 0)
	goal(5)
	step(0)
	step(0)
	eq(value(), 5)
end))

known("bug/children-return-nothing", "upstream bug: a child function that returns nil and then children again loses track of them", scoped(function()
	local on = source(true)
	local child = create("Frame")({ Name = "child" })
	local frame = create("Frame")({
		function()
			return if on() then child else nil
		end,
	})
	step(0)
	eq(child.Parent, frame)
	on(false)
	step(0)
	eq(child.Parent, nil)
	on(true)
	step(0)
	eq(child.Parent, frame)
end))

test("deferred/error-keeps-the-others", scoped(function()
	local s, runs = source(1), 0
	fluid.deferred(function()
		if s() == 2 then
			error("boom")
		end
	end)
	fluid.deferred(function()
		s()
		runs += 1
	end)
	s(2)
	step(0)
	step(0)
	eq(runs, 2)
	s(3)
	step(0)
	eq(runs, 3)
end))

H.finish("test/tests.json")
