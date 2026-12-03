local action = require("../instances/action")
local cleanup = require("../reactive/cleanup")
local graph = require("../reactive/graph")

-- how many bindings want a tag. tags that were there before are not counted, and stay
local counts: { [Instance]: { [string]: number } } = setmetatable({}, { __mode = "k" }) :: any

local function bind_tag(instance: Instance, tag: string)
	local tag_counts = counts[instance] or {}
	local count = tag_counts[tag] or 0
	if count == 0 and instance:HasTag(tag) then
		return
	end

	counts[instance] = tag_counts
	tag_counts[tag] = count + 1
	instance:AddTag(tag)

	cleanup(function()
		tag_counts[tag] -= 1
		if tag_counts[tag] == 0 then
			tag_counts[tag] = nil
			instance:RemoveTag(tag)
		end
	end)
end

local function tags(tags: { string | () -> string? }): action.Identity
	return action.create(function(instance)
		graph.set_group(graph.new_group("bind tags"))
		for _, tag in tags do
			if typeof(tag) == "string" then
				bind_tag(instance, tag)
				continue
			end
			graph.create_reactive_node(graph.assert_stable_parent(), function(): nil
				local current = tag()
				return if current then bind_tag(instance, current) else nil
			end, "deferred", nil)
		end
		graph.clear_group()
	end)
end

return tags
