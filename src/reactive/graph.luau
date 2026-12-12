local logging = require("../logging")
local no_yield = require("../utils/no_yield")
local result = require("../result")
local scheduler = require("../scheduler")
local types = require("./types")

local dev_mode = _G.__DEV__ == true

-- groups are an internal way of organizing nodes within developer mode to enhance
-- and add additonial debugging information for the user. nodes, should NEVER be part of multiple groups!
export type NodeGroup = {
	read name: string,

	-- nodes that are part of the group
	[number]: Node<unknown> | SourceNode<unknown>,
}

export type SourceNode<T> = {
	last_evaluation: number,
	read state: "clean",
	effect: false,

	cached_value: T,

	--- Other nodes that depend on the result of this node.
	read dependents: { ReactiveNode<T> },
}

export type StableNode<T> = {
	last_evaluation: number,
	read parent: Node<T> | false,
	read children: { Node<T> },

	--- Describes the effect to run to compute the result of this node.
	effect: false,

	read state: "clean",
	read cached_value: T,

	-- Cleanup functions run when the node dies
	read cleanups: { () -> () },
}

export type ReactiveNode<T> = {
	last_evaluation: number,
	read parent: Node<T> | false,
	read children: { Node<T> },

	--- Describes the effect to run to compute the result of this node.
	effect: types.Effect<T>,
	-- async is similar to eager, but unlike eager does not actually update the
	-- value. this is necessary to support a proper async reactive primitive
	read evaluation: "eager" | "deferred" | "lazy" | "dead" | "async",

	-- clean: the cached_value result can be used immediately
	-- dirty: you need to recompute the node
	-- thread: the node is already being recomputed - throw an error!
	-- dead: the node is dead
	state: "clean" | "dirty" | thread | "dead",
	-- the version when the effect last ran: dependencies that changed later make it run again
	last_run: number,
	-- untrack() is running
	untracked: boolean?,

	cached_value: T,

	read cleanups: { () -> () },

	depending_on: { SourceNode<T> | ReactiveNode<T> },
	read dependents: { ReactiveNode<T> },
}

export type Node<T> = ReactiveNode<T> | StableNode<T>

local graph
local processing_node: { [thread]: Node<unknown> } = setmetatable({}, { __mode = "k" }) :: any
local node_groups: { [Node<unknown> | SourceNode<unknown>]: NodeGroup } = setmetatable(
	{},
	{ __mode = "k" }
)
local deferred_nodes = {}
-- deferred nodes that wrote to a dependency of their own, they run again in the next flush
local deferred_again = {}
local current_group: NodeGroup? = nil
local version = 0

local function bump_version()
	version += 1
	return version
end

local function get_scope()
	return processing_node[coroutine.running()]
end

local function set_scope(node: Node<any>?)
	processing_node[coroutine.running()] = node
end

-- for threads that get cancelled, they can't reset their scope
local function forget_thread(thread: thread)
	processing_node[thread] = nil
end

local function new_group(name: string): NodeGroup
	if not dev_mode then
		return nil :: any
	end

	return setmetatable({
		name = name,
	}, { __mode = "v" }) -- __mode doesn't collect garbage on strings
end

local function set_group(group: NodeGroup)
	if not dev_mode then
		return
	end

	current_group = group
end

local function clear_group()
	if not dev_mode then
		return
	end

	current_group = nil
end

local function get_group(node: Node<unknown> | SourceNode<unknown>): NodeGroup?
	return node_groups[node]
end

local function run_as_unsafe<T..., U...>(owner: Node<any>?, fn: (U...) -> T..., ...: U...): T...
	local previous_processing = get_scope()
	set_scope(owner)

	-- development mode runs effects in a thread of their own
	if owner and type(owner.state) == "thread" then
		(owner :: any).state = coroutine.running()
	end

	local a, b = fn(...)

	set_scope(previous_processing)
	return a, b
end

local function run_as<T, U...>(owner: Node<any>?, fn: (U...) -> T, ...: U...): result.Identity<T, unknown>
	local previous_processing = get_scope()
	set_scope(owner)

	local no_yield_check = dev_mode
		and (owner == nil or not owner.effect or owner["evaluation"] ~= "async")

	local call: result.Identity<T, unknown>
	if no_yield_check then
		local ok, r1 = pcall(no_yield, graph.run_as_unsafe, owner, fn, ...)
		call = if ok
			then result.ok(r1)
			else result.fail(string.match(r1, "failed to run thread: (.-)\ntrace:\n(.*)"))
	else
		call = result.call(fn, ...)
	end

	set_scope(previous_processing)

	return call
end

local deferred_thread: thread?
local function defer_node<T>(node: ReactiveNode<T>)
	if node.state == "dirty" then
		return
	end
	table.insert(if type(node.state) == "thread" then deferred_again else deferred_nodes, node)
	node.state = "dirty" :: any

	if deferred_thread == nil then
		deferred_thread = scheduler.defer(function()
			assert(graph)

			deferred_thread = nil
			graph.flush_deferred_nodes()
		end)
	end
end

local function push_dependency<T>(node: SourceNode<T> | ReactiveNode<T>)
	local scope = get_scope()
	if not (scope and scope.effect) or scope.untracked then
		return
	end

	assert(scope ~= node, `node tried to add itself as dependency`)

	-- the same read again, as in a loop
	local depending_on = scope.depending_on
	if depending_on[#depending_on] == node then
		return
	end

	table.insert(node.dependents, scope)
	table.insert(depending_on, node)
end

local function find_and_swap_pop<T>(t: { T }, v: T, hint: number?)
	local i = if hint and rawequal(t[hint], v) then hint else table.find(t, v) :: number
	local n = #t
	t[i] = t[n]
	t[n] = nil
end

local function flush_cleanups<T>(node: Node<T>)
	local cleanups = node.cleanups
	if cleanups[1] == nil then
		return
	end

	-- one that throws must not stop the others, or run again
	(node :: any).cleanups = {}
	for _, fn in cleanups do
		local ok, err = pcall(fn)
		if not ok then
			logging.warn(`cleanup error: {err}`)
		end
	end
end

local function remove_dependencies<T>(node: Node<T>, hint: number?)
	if not node.depending_on then -- a stable node
		return
	end

	for _, dependency in node.depending_on do
		find_and_swap_pop(dependency.dependents, node, hint)
	end
	table.clear(node.depending_on)
end

local function destroy<T>(node: Node<T>)
	if node.depending_on then
		node.state = "dead" :: any
	end

	flush_cleanups(node)
	remove_dependencies(node)

	if node.parent then
		find_and_swap_pop(node.parent.children, node)

		node.parent = false :: any -- TODO: Luau type state issue
	end

	while node.children[1] do
		destroy(node.children[1])
	end
	table.clear(node.children)
end

local function destroy_owned<T>(node: Node<T>)
	while node.children[1] do
		destroy(node.children[1])
	end
	table.clear(node.children)
end

local function is_similar(a: unknown, b: unknown): boolean
	local both_are_tables = type(a) == "table"
		and type(b) == "table"
		and not table.isfrozen(a :: any)
		and not table.isfrozen(b :: any)

	return if both_are_tables then false else a == b
end

--- Runs the effect of a dirty node if one of its dependencies changed. Returns the failure, if there is one.
local function refresh<T>(node: ReactiveNode<T>, hint: number?): result.Identity<T, string>?
	local changed = #node.depending_on == 0
	for _, dependency in node.depending_on do
		if dependency.state == "dirty" then
			refresh(dependency :: ReactiveNode<T>)
		end

		if dependency.last_evaluation > node.last_run then
			changed = true
			break
		elseif dependency.state == coroutine.running() then
			-- it is being computed further up. the node stays dirty
			return result.fail(
				`a recursive dependency has been found, which may result in an infinite loop. this should be unreachable`,
				debug.traceback(nil, 2)
			)
		end
	end

	if node.state == "dead" then
		return nil
	end

	if not changed then
		node.state = "clean"
		return nil
	end

	flush_cleanups(node)
	destroy_owned(node)
	-- A direct subscriber often occupies its pending index. With multiple reads
	-- the same edge can occur twice, so preserve the first-match removal order.
	remove_dependencies(node, if hint and #node.depending_on == 1 then hint else nil)

	local started = version
	node.state = coroutine.running()
	node.untracked = nil
	local previous_result = node.cached_value
	local call = run_as(node, node.effect, previous_result)

	if not call.success then
		logging.warn(`effect error: {call.err} {call.trace}`)
	end

	if node.state == "dead" then -- it destroyed itself
		flush_cleanups(node)
		destroy_owned(node)
		remove_dependencies(node)
		if call.success and node.evaluation ~= "async" then
			node.cached_value = call.value
		end
	elseif node.state == "dirty" then
		-- it wrote to one of its dependencies
		node.last_run = started
	else
		-- also if it errored, we don't want to re-run it for the same values
		node.state = "clean"
		node.last_run = version
	end

	if not call.success then
		return result.fail(`effect error: {call.err}`, call.trace)
	end

	if
		node.state ~= "dead"
		and node.evaluation ~= "async"
		and (node.evaluation == "eager" or not is_similar(previous_result, call.value))
	then
		node.last_evaluation = bump_version()
		node.cached_value = call.value
	end

	return nil
end

local function evaluate_node<T>(node: SourceNode<T> | ReactiveNode<T>): result.Identity<T, string>
	local state = node.state
	if node.effect == false or state == "clean" then
		push_dependency(node :: SourceNode<T> | ReactiveNode<T>)
	elseif state == "dirty" then
		-- what the dependencies read is no dependency of the reader
		local thread = coroutine.running()
		local scope = processing_node[thread]
		processing_node[thread] = nil
		local failure = refresh(node :: ReactiveNode<T>)
		processing_node[thread] = scope

		-- also after an error, the reader wants to know when it is fixed
		if node.state ~= "dead" then
			push_dependency(node)
		end

		if failure then
			return failure
		end
	elseif coroutine.running() == state then
		return result.fail(
			`this creates a recursive dependency, which can result in creating a infinite loop.`,
			debug.traceback(nil, 2)
		)
	end

	-- todo: should it be allowed to read a node that another thread computes?
	return result.ok(node.cached_value)
end

local function invalidate_loop<T>(
	node: SourceNode<T> | ReactiveNode<T>,
	pending: { ReactiveNode<any> }
)
	if node.state == "dirty" then
		return
	end

	for _, value in node.dependents do
		if value.state == "dead" then
			continue
		end
		invalidate_loop(value, pending)
		if value.evaluation == "eager" or value.evaluation == "async" then
			value.state = "dirty"
			table.insert(pending, value)
		elseif value.evaluation == "deferred" then
			defer_node(value)
		elseif value.evaluation == "lazy" then
			value.state = "dirty"
		end
	end
end

local function invalidate<T>(node: ReactiveNode<T> | SourceNode<T>)
	if node.dependents[1] == nil then
		return
	end

	-- a list of its own: effects can write to sources
	local pending = {}
	invalidate_loop(node, pending)

	local thread = coroutine.running()
	local scope = processing_node[thread]
	processing_node[thread] = nil

	for index, value in pending do
		if value.state ~= "dirty" or not value.effect then
			continue
		end

		-- in the order they were read. what comes after a change may not be needed anymore
		for _, dependency in value.depending_on do
			if dependency.state == "dirty" then
				refresh(dependency :: ReactiveNode<any>)
			end
			if dependency.last_evaluation > value.last_run then
				break
			end
		end

		if value.state == "dirty" then
			refresh(value, index)
		end
	end

	processing_node[thread] = scope
end

graph = {
	-- re-exports of local utilities
	get_scope = get_scope,
	set_scope = set_scope,
	forget_thread = forget_thread,

	flush_cleanups = flush_cleanups,
	destroy_owned = destroy_owned,

	defer_node = defer_node,

	invalidate = invalidate,
	destroy = destroy,
	run_as_unsafe = run_as_unsafe,
	push_dependency = push_dependency,
	evaluate_node = evaluate_node,
	run_as = run_as,

	new_group = new_group,
	set_group = set_group,
	clear_group = clear_group,
	get_group = get_group,
}

function graph.flush_deferred_nodes()
	for _, node in deferred_nodes do
		local result = evaluate_node(node)

		if result.success == false then
			warn(`deferred node error: {result}`)
		end
	end

	table.clear(deferred_nodes)

	deferred_nodes, deferred_again = deferred_again, deferred_nodes
end

function graph.create_reactive_node<T>(
	parent: StableNode<T> | false,
	effect: types.Effect<T> | false,
	evaluation: "eager" | "deferred" | "lazy" | "async",
	cached_value: T
): ReactiveNode<T>
	local node: ReactiveNode<T> = {
		parent = parent,
		last_evaluation = bump_version(),
		last_run = 0,

		effect = effect,
		evaluation = evaluation,
		state = "dirty",
		cached_value = cached_value,
		depending_on = {},
		dependents = {},

		children = {} :: { Node<T> },
		cleanups = {},
	}

	if current_group then
		table.insert(current_group, node)
		node_groups[node] = current_group
	end

	if parent then
		table.insert(parent.children, node)
	end

	if evaluation == "deferred" then
		table.insert(deferred_nodes, node)
	end

	return node
end

function graph.create_stable_node<T>(parent: Node<T> | false)
	local node: StableNode<T> = {
		parent = parent,

		effect = false,
		state = "clean",
		last_evaluation = bump_version(),

		cached_value = nil,

		children = {},
		cleanups = {},
	}

	if current_group then
		table.insert(current_group, node)
		node_groups[node] = current_group
	end

	if parent then
		table.insert(parent.children, node)
	end

	return node
end

function graph.create_source_node<T>(value: T): SourceNode<T>
	local node: SourceNode<T> = {
		last_evaluation = bump_version(),
		effect = false,
		cached_value = value,
		state = "clean",
		dependents = {},
	}

	if current_group then
		table.insert(current_group, node)
		node_groups[node] = current_group
	end

	return node
end

function graph.update_source_node<T>(node: SourceNode<T>, value: T)
	if is_similar(node.cached_value, value) then
		return
	end
	node.last_evaluation = bump_version()
	node.cached_value = value
	invalidate(node)
end

function graph.push_cleanup<T>(scope: Node<T>, cleanup: () -> ())
	table.insert(scope.cleanups, cleanup)
end

function graph.assert_scope<T>(): ReactiveNode<T> | StableNode<T>
	return assert(get_scope(), "reactive scope error thing, TODO error message")
end

function graph.assert_stable_parent<T>(): StableNode<T>
	local scope = get_scope()

	if not scope then
		error(`cannot call {debug.info(2, "n")} without a parent scope`, 2)
	elseif scope.effect ~= false and not scope.untracked then
		error(
			`cannot call {debug.info(2, "n")} while the parent scope is reactive - this might be a component. consider using untrack() while creating the components.`,
			2
		)
	end

	return scope :: StableNode<T>
end

return graph
