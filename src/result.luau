type OkResult<T> = {
	success: true,
	value: T,
}

type FailResult<T> = {
	success: false,
	err: T,
	trace: string,
}

export type Identity<T, E> = OkResult<T> | FailResult<E>

local function tostring_result<T>(result: FailResult<T>)
	return `err: {result.err}, trace: {result.trace}`
end

local metatable = { __tostring = tostring_result }

local function ok<T>(value: T): OkResult<T>
	return setmetatable({
		success = true :: true,
		value = value :: T,
	}, metatable)
end

local function fail<T>(value: T, trace: string): FailResult<T>
	return setmetatable({
		success = false :: false,
		err = value,
		trace = trace,
	}, metatable)
end

-- errors that untrack() passes on would lose the trace of the function that failed
local kept: { err: unknown, trace: string }?
local function keep_trace(err: unknown): unknown
	if not kept or kept.err ~= err then
		kept = { err = err, trace = debug.traceback(nil, 2) }
	end
	return err
end

--- The trace of an error that untrack() passed on, for its first reader
local function take_trace(err: unknown): string?
	-- the error can have text around it when it comes from another thread
	local trace = if kept and string.find(tostring(err), tostring(kept.err), 1, true)
		then kept.trace
		else nil
	kept = nil
	return trace
end

local function call<OK, T...>(fn: (T...) -> OK, ...: T...): Identity<OK, unknown>
	local success, value: any = xpcall(fn, function(err: string)
		local message = string.gsub(tostring(err), "^.-:%d+:%s*", "", 1)
		local trace = take_trace(err) or debug.traceback(nil, 2)

		return {
			message = message,
			trace = trace,
		}
	end, ...)

	if not success then
		return fail(value.message, value.trace)
	else
		return ok(value)
	end
end

return {
	call = call,
	keep_trace = keep_trace,
	take_trace = take_trace,
	fail = fail,
	ok = ok,
}
