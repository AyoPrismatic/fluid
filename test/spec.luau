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
		-- a root, but one that may yield in development mode
		local node = fluid.graph.create_stable_node(false)
		fluid.graph.run_as_unsafe(node, fn)
		fluid.graph.destroy(node)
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

test("bug/root-returns-all-values", function()
	local _, a, b, c = root(function()
		return 1, nil, 3
	end)
	deepEq({ a, b == nil, c }, { 1, true, 3 })
end)

test("bug/dev-mode-default", function()
	local old = H.env.studio
	H.env.studio = false
	local _, live = load(nil)
	H.env.studio = true
	local _, studio = load(nil)
	H.env.studio = old
	deepEq({ live.__DEV__ or false, studio.__DEV__ or false }, { false, true })
end)

test("bug/spring-overdamped", scoped(function()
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

test("bug/spring-sleeps-while-moving-down", scoped(function()
	local goal = source(10)
	local value, control = fluid.spring(goal, 5, 0.2)
	steps(1)
	control({ position = 10.0005, velocity = -0.1 })
	step(1 / 60)
	eq(value() ~= 10 and value() < 10, true, tostring(value()))
end))

test("bug/effect-after-destroy", function()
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

test("bug/effect-destroyed-by-an-earlier-effect", function()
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

test("bug/untrack-error", scoped(function()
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

test("bug/for-keys-false", scoped(function()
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

test("bug/destroyed-animations-stop", function()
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

test("bug/lerp-without-time", scoped(function()
	local goal = source(0)
	local value = fluid.lerp(goal, 0)
	goal(5)
	step(0)
	step(0)
	eq(value(), 5)
end))

test("bug/children-return-nothing", scoped(function()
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

-- From the reviews (Opus 5.5, GPT 6.2 Sol) -------------------------------------------------------

-- what Fluid warns about while fn runs
local function warned(fn)
	local list = H.scheduler.warnings
	table.clear(list)
	fn()
	local copy = table.clone(list)
	table.clear(list)
	return copy
end
local function logged_effect(read)
	local log = {}
	fluid.effect(function()
		table.insert(log, tostring(read()))
	end)
	return log
end

test("bug/effects-of-lists", scoped(function()
	for _, name in { "for_keys", "for_values" } do
		local input = source({ a = "x", b = "y" })
		local out = fluid[name](input, function(value)
			return value
		end)
		local log = logged_effect(function()
			return #out()
		end)
		input({ a = "x" })
		input({ a = "x", c = "z", d = "w" })
		input({})
		deepEq(log, { "2", "1", "3", "0" })
	end
end))

test("bug/effects-of-derives-that-write", scoped(function()
	local s, other = source(1), source(0)
	local d = fluid.derive(function()
		other(s())
		return s()
	end)
	local log = logged_effect(d)
	s(2)
	s(3)
	deepEq(log, { "1", "2", "3" })

	local key = source("a")
	local switched = fluid.switch_delay(key)({
		a = function()
			return "A"
		end,
		b = function()
			return "B"
		end,
	})
	log = logged_effect(function()
		return table.concat(switched(), "+")
	end)
	key("b")
	key("a")
	deepEq(log, { "A", "B", "A" })
end))

test("bug/unchanged-derives-are-dependencies", scoped(function()
	local s = source(1)
	local positive = fluid.derive(function()
		return s() > 0
	end)
	local text = fluid.derive(function()
		return if positive() then "pos" else "neg"
	end)
	text()
	s(2)
	positive()
	local log = logged_effect(text)
	s(-1)
	deepEq(log, { "pos", "neg" })
end))

-- random graphs of derives, effects and deferred effects against plain functions
test("bug/random-graphs", function()
	local wrong = {}
	for seed = 1, 1000 do
		math.randomseed(seed)
		local rnd, bad = math.random, false
		root(function()
			local values, sources, pure, nodes = {}, {}, {}, {}
			for i = 1, 3 do
				values[i] = rnd(0, 3)
				sources[i] = source(values[i])
				nodes[i] = sources[i]
				pure[i] = function()
					return values[i]
				end
			end
			for i = 4, 4 + rnd(1, 6) do
				local a, b, c, kind = rnd(1, i - 1), rnd(1, i - 1), rnd(1, i - 1), rnd(1, 3)
				local function make(list)
					return function()
						if kind == 1 then
							return (list[a]() + list[b]()) % 4
						elseif kind == 2 then
							return if list[a]() > 1 then list[b]() else list[c]()
						end
						return if list[a]() > 1 then 1 else 0
					end
				end
				nodes[i], pure[i] = fluid.derive(make(nodes)), make(pure)
			end
			local effects = {}
			local function value(list, e)
				return list[e.a]() * 10 + (if list[e.a]() > 0 then list[e.b]() else 0)
			end
			local function add()
				local e = { a = rnd(1, #nodes), b = rnd(1, #nodes), deferred = rnd(1, 3) == 1 }
				table.insert(effects, e);
				(if e.deferred then fluid.deferred else fluid.effect)(function()
					e.seen = value(nodes, e)
				end)
			end
			add()
			for _ = 1, 15 do
				local op = rnd(1, 6)
				if op == 1 then
					add()
				elseif op == 2 then
					local i = rnd(1, #nodes)
					bad = bad or nodes[i]() ~= pure[i]()
				else
					local i = rnd(1, 3)
					values[i] = rnd(0, 3)
					sources[i](values[i])
				end
				if rnd(1, 2) == 1 then
					step(0)
				end
				for _, e in effects do
					bad = bad or not e.deferred and e.seen ~= value(pure, e)
				end
			end
			step(0)
			for _, e in effects do
				bad = bad or e.seen ~= value(pure, e)
			end
		end)()
		if bad then
			table.insert(wrong, seed)
		end
	end
	eq(#wrong, 0, `seed {wrong[1]}`)
end)

test("bug/a-cleanup-that-throws", scoped(function()
	local a, b, runs, cleaned = source(1), source(1), 0, 0
	fluid.effect(function()
		a()
		fluid.cleanup(function()
			error("bad")
		end)
	end)
	local destroy = root(function()
		fluid.cleanup(function()
			error("bad")
		end)
		fluid.cleanup(function()
			cleaned += 1
		end)
		fluid.effect(function()
			b()
			runs += 1
		end)
	end)
	fluid.deferred(function()
		a()
		fluid.cleanup(function()
			error("bad")
		end)
	end)
	local warnings = warned(function()
		a(2)
		b(2)
		step(0)
		eq(runs, 2)
		destroy()
		b(3)
	end)
	eq(runs, 2)
	eq(cleaned, 1)
	eq(#warnings >= 3, true, "reported")
end))

test("bug/the-render-loop-survives-errors", function()
	local alone = load(process.env.DEV ~= nil) -- keeps its own loop
	local goal, value
	warned(function()
		alone.root(function()
			goal = alone.source(0)
			value = alone.spring(goal, 10, 1)
			alone.lerp("text", 1)
			local s = alone.source(0)
			alone.deferred(function()
				s()
				alone.cleanup(function()
					error("bad")
				end)
			end)
			s(1)
		end)
		for _ = 1, 5 do
			H.step(1 / 60)
		end
		goal(100)
		for _ = 1, 200 do
			H.step(1 / 60)
		end
	end)
	alone.provide_scheduler()
	H.takeErrors()
	eq(math.abs(value() - 100) < 1, true, tostring(value()))
end)

test("bug/derives-that-fail-first", scoped(function()
	local s = source(0)
	local d = fluid.derive(function()
		if s() == 0 then
			error("zero")
		end
		return s()
	end)
	local seen
	warned(function()
		fluid.effect(function()
			seen = d()
		end)
		s(1)
	end)
	eq(seen, 1)
	s(2)
	eq(seen, 2)
end))

test("bug/unneeded-derives-stay-asleep", scoped(function()
	local item = source({ name = "x" })
	local name = fluid.derive(function()
		return item().name
	end)
	local log
	local warnings = warned(function()
		log = logged_effect(function()
			return if item() then name() else "none"
		end)
		item(nil)
	end)
	deepEq(log, { "x", "none" })
	eq(#warnings, 0, warnings[1])
end))

test("bug/inner-derives-are-no-dependency", scoped(function()
	local s, t, runs = source(1), source(false), 0
	local inner = fluid.derive(function()
		return s()
	end)
	local outer = fluid.derive(function()
		return inner() > 0
	end)
	outer()
	fluid.effect(function()
		runs += 1
		if t() then
			outer()
		end
	end)
	s(2)
	t(true)
	s(3)
	s(4)
	eq(runs, 2)
end))

test("bug/writes-in-untrack", scoped(function()
	local s = source(1)
	fluid.effect(function()
		if s() < 4 then
			fluid.untrack(function()
				s(s() + 1)
			end)
		end
	end)
	eq(s(), 4)

	local id = source(1)
	local value = fluid.async(function()
		local current = id()
		return fluid.untrack(function()
			task.wait(0.2)
			return current * 10
		end)
	end)
	task.wait(0.05)
	id(2)
	step(0)
	task.wait(1)
	eq(value(), 20)
end))

test("bug/deferred-writes-its-own-dependency", scoped(function()
	local s = source(1)
	fluid.deferred(function()
		if s() < 4 then
			s(s() + 1)
		end
	end)
	for _ = 1, 5 do
		step(0)
	end
	eq(s(), 4)
end))

test("bug/untrack-keeps-the-stack", scoped(function()
	local function failing_function()
		error("inner")
	end
	local warnings = warned(function()
		fluid.effect(function()
			fluid.untrack(function()
				failing_function()
			end)
		end)
	end)
	eq(string.find(warnings[1], "failing_function", 1, true) ~= nil, true, warnings[1])
end))

test("bug/errors-of-effects-that-destroy-themselves", function()
	local s = source(1)
	local warnings = warned(function()
		root(function(destroy)
			fluid.effect(function()
				if s() == 2 then
					destroy()
					error("lost error")
				end
			end)
			s(2)
		end)
	end)
	eq(#warnings, 1)
	throws(function()
		root(function(destroy)
			destroy()
			error("real error")
		end)
	end, "real error")
	local value
	root(function(destroy)
		value = fluid.derive(function()
			destroy()
			return 5
		end)
	end)
	eq(value(), 5)
end)

test("bug/a-derive-that-reads-itself", scoped(function()
	local d
	d = fluid.derive(function()
		return d()
	end)
	warned(function()
		eq(pcall(d), false)
	end)
	local dev = load(true)
	dev.provide_scheduler()
	warned(function()
		dev.root(function()
			local e
			e = dev.derive(function()
				return e()
			end)
			eq(pcall(e), false)
		end)
	end)
end))

test("bug/an-async-hides-its-own-scope", scoped(function()
	local ready = source(false)
	local view = fluid.show(function()
		return not ready()
	end, function()
		fluid.async(function()
			task.wait(0.1)
			ready(true)
			return 1
		end)
		return "loading"
	end, "done")
	local log = logged_effect(view)
	task.wait(0.5)
	deepEq(log, { "loading", "done" })
end))

test("bug/a-child-between-two-containers", scoped(function()
	local where, item = source("one"), create("Frame")({ Name = "item" })
	local containers = {}
	for _, name in { "one", "two" } do
		containers[name] = create("Frame")({
			function()
				return if where() == name then item else nil
			end,
		})
	end
	step(0)
	eq(item.Parent, containers.one)
	where("two")
	step(0)
	eq(item.Parent, containers.two)
	where("one")
	step(0)
	eq(item.Parent, containers.one)
end))

local function alive(weak)
	H.collect()
	local n = 0
	for _ in weak do
		n += 1
	end
	return n
end

test("bug/leaks", scoped(function()
	local id, threads, roots = source(0), setmetatable({}, { __mode = "k" }), setmetatable({}, { __mode = "k" })
	local destroy = root(function()
		fluid.async(function()
			id()
			threads[coroutine.running()] = true
			task.wait(1000)
		end)
		fluid.effect(function()
			id()
			root(function()
				roots[fluid.graph.get_scope()] = true
			end)
		end)
	end)
	for i = 1, 20 do
		id(i)
		step(0)
	end
	destroy()
	local a, b = alive(threads), alive(roots)
	eq(a <= 1 and b <= 1, true, `{a} threads, {b} roots`)
end))

test("bug/delays-end-with-their-parent", function()
	for _, name in { "for_keys", "for_values", "switch_delay" } do
		local input, weak = source({ a = "a" }), setmetatable({}, { __mode = "v" })
		local destroy, out = root(function()
			local function made()
				local value = {}
				weak[1] = value
				return value, 100
			end
			if name == "switch_delay" then
				return fluid.switch_delay(function()
					return input().a
				end)({ a = made })
			end
			return fluid[name](input, made)
		end)
		out()
		input({})
		out()
		destroy()
		out = nil
		H.collect()
		eq(weak[1], nil, name)
	end
end)

test("bug/transforms-that-fail", scoped(function()
	for _, name in { "for_keys", "for_values" } do
		local input, tick, made, live = source({ a = "x" }), source(0), 0, 0
		local out = fluid[name](input, function()
			made += 1
			fluid.effect(function()
				tick()
				live += 1
			end)
			if made <= 3 then
				error("boom")
			end
			return made
		end)
		warned(function()
			for _ = 1, 5 do
				pcall(out)
				input({ a = "x" })
			end
		end)
		out()
		live = 0
		tick(1)
		eq(live, 1, name)
	end
end))

test("bug/an-interval-that-stops-in-its-step", scoped(function()
	local destroy, n = nil, 0
	destroy = root(function()
		fluid.interval(function()
			if destroy then
				destroy()
			end
		end)
	end)
	fluid.interval(function()
		n += 1
	end)
	step(0.1)
	eq(n, 2)
end))

known("decision/interval-rate", "the upstream test 'micro last evaulations' wants an exact period to be skipped", scoped(function()
	local n, total = -1, 0
	fluid.interval(function(dt)
		n += 1
		total += dt
	end, 4)
	for _ = 1, 8 do
		step(0.25)
	end
	eq(n, 8)
	eq(total, 2)
	local m = -1
	total = 0
	fluid.interval(function(dt)
		m += 1
		total += dt
	end, 25)
	for _ = 1, 600 do
		step(1 / 60)
	end
	eq(m >= 248 and m <= 250, true, tostring(m))
end))

test("bug/controls-of-destroyed-scopes", function()
	local goal, set = source(0), nil
	local destroy, value, control, asynced = root(function()
		local a = fluid.async(function(setter)
			set = setter
			return 1
		end)
		local v, c = fluid.spring(goal, 1, 1)
		return v, c, a
	end)
	eq(asynced(), 1)
	destroy()
	control({ position = 10 })
	step(1 / 60)
	eq(value(), 0)
	set(99)
	eq(asynced(), 1)
end)

test("bug/show-false", scoped(function()
	eq(fluid.show(source(false), true, false)(), false)
end))

test("bug/tags-are-shared", scoped(function()
	local current = source("Both")
	local frame = H.instance("Frame", "Tagged")
	frame:AddTag("Before")
	local destroy = root(function()
		fluid.bind(frame, { fluid.tags({ "Both", "Before", current }) })
	end)
	step(0)
	eq(frame:HasTag("Both"), true)
	current("Other")
	step(0)
	eq(frame:HasTag("Both") and frame:HasTag("Other"), true)
	destroy()
	eq(frame:HasTag("Both") or frame:HasTag("Other"), false)
	eq(frame:HasTag("Before"), true)
end))

test("bug/messages-with-colons", scoped(function()
	local warnings = warned(function()
		fluid.effect(function()
			error("event at 10:30: nothing to do")
		end)
	end)
	eq(string.find(warnings[1], "event at 10:30: nothing to do", 1, true) ~= nil, true, warnings[1])
end))

test("graph/glitch-free-diamond", scoped(function()
	local s = source(1)
	local a = fluid.derive(function()
		return s() * 2
	end)
	local b = fluid.derive(function()
		return s() * 3
	end)
	local log = logged_effect(function()
		return a() + b()
	end)
	s(2)
	s(3)
	deepEq(log, { "5", "10", "15" })
end))

test("graph/unchanged-inputs-don't-rerun", scoped(function()
	local s, runs = source(1), 0
	local positive = fluid.derive(function()
		return s() > 0
	end)
	local after = fluid.derive(function()
		runs += 1
		return positive()
	end)
	fluid.effect(after)
	for i = 2, 20 do
		s(i)
	end
	eq(runs <= 2, true, tostring(runs))
end))

test("graph/fanout-runs-each-once", scoped(function()
	local s, seen = source(0), {}
	for i = 1, 5 do
		seen[i] = {}
		root(function(destroy)
			fluid.effect(function()
				table.insert(seen[i], s())
				if i == 3 and s() == 2 then
					destroy()
				end
			end)
		end)
	end
	for value = 1, 4 do
		s(value)
	end
	for i = 1, 5 do
		deepEq(seen[i], if i == 3 then { 0, 1, 2 } else { 0, 1, 2, 3, 4 })
	end
end))

test("graph/repeated-and-dropped-dependencies", scoped(function()
	local a, b, both, runs, seen = source(1), source(1), source(true), 0, nil
	fluid.effect(function()
		runs += 1
		seen = if both() then a() + a() + b() + a() else b()
	end)
	local function write(s, value, expected_runs, expected)
		s(value)
		deepEq({ runs, seen }, { expected_runs, expected })
	end
	write(a, 2, 2, 7)
	write(b, 2, 3, 8)
	write(both, false, 4, 2)
	write(a, 3, 4, 2) -- dropped, however often it was read
	write(b, 3, 5, 3)
	write(both, true, 6, 12)
	write(a, 4, 7, 15)
end))

test("graph/fanout-with-duplicate-edges", scoped(function()
	local a, b, log = source(0), source(0), {}
	for i = 1, 5 do
		fluid.effect(function()
			a()
			if i == 2 then
				b()
				a()
			end
			table.insert(log, i)
		end)
	end
	-- Removing the first matching edge determines the order on the next write.
	for value, expected in { "12345", "41325", "24135", "32415" } do
		table.clear(log)
		a(value)
		eq(table.concat(log), expected)
	end
end))

test("graph/writes-inside-a-fanout", scoped(function()
	local a, b, c, seen = source(0), source(0), source(0), {}
	local function watch(name, s)
		seen[name] = {}
		fluid.effect(function()
			table.insert(seen[name], s())
		end)
	end
	-- Nested writes during cleanup and evaluation must leave the outer queue intact.
	watch("a1", a)
	fluid.effect(function()
		local value = a()
		b(value)
		fluid.cleanup(function()
			c(value + 1)
		end)
	end)
	watch("a2", a)
	watch("b1", b)
	watch("b2", b)
	watch("c", c)
	a(1)
	a(2)
	for _, name in { "a1", "a2", "b1", "b2", "c" } do
		deepEq(seen[name], { 0, 1, 2 })
	end
end))

H.finish("test/tests.json")
