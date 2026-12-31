local shell = require("shell")
local path = (shell.getRunningProgram and shell.getRunningProgram() or "")
local dir = path:match("^(.*)/monitor%.lua$") or debug.getinfo(1,"S").source:gsub("^@", ""):match("^(.*)/monitor%.lua$") or shell.getWorkingDirectory()
return assert(loadfile(dir .. "/main.lua"))({dir=dir, readonly=true})
