-- Assemble newline-delimited socket messages, keeping only the unfinished frame.
local has_buffer, buffer = pcall(require, "string.buffer")
local M = {}

function M.new()
	local pending = has_buffer and buffer.new() or {}
	local partial = false
	local function reset()
		if has_buffer then
			pending:reset()
		else
			pending = {}
		end
		partial = false
	end
	local function append(part)
		if has_buffer then
			pending:put(part)
		else
			pending[#pending + 1] = part
		end
		partial = true
	end
	local function feed(chunk, on_line)
		local pos = 1
		while pos <= #chunk do
			local nl = chunk:find("\n", pos, true)
			if not nl then
				append(chunk:sub(pos))
				break
			end
			local line = chunk:sub(pos, nl - 1)
			if partial then
				append(line)
				line = has_buffer and pending:get() or table.concat(pending)
				reset()
			end
			on_line(line)
			pos = nl + 1
		end
	end
	return { feed = feed, reset = reset }
end

return M
