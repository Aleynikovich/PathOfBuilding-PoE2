-- Path of Building (fork)
--
-- Module: Engine / Stdio
-- Runs the engine as a child process, for hosts that can't embed LuaJIT:
-- one JSON request per line on stdin, one JSON answer per line on stdout.
-- The first line it prints is the answer to "ping", once PoB has loaded.
--
-- Start it with src/ as the working directory:
--   luajit Ext/Engine/Stdio.lua
--
local stdout = io.stdout
local Engine = dofile("Ext/Engine/Boot.lua")

stdout:write(Engine.Handle('{"cmd":"ping"}'), "\n")
stdout:flush()
for line in io.lines() do
	if line ~= "" then
		stdout:write(Engine.Handle(line), "\n")
		stdout:flush()
	end
end
