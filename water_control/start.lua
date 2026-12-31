local shell = require("shell")
local path = (shell.getRunningProgram and shell.getRunningProgram() or "")
local dir = path:match("^(.*)/start%.lua$") or debug.getinfo(1,"S").source:gsub("^@", ""):match("^(.*)/start%.lua$") or shell.getWorkingDirectory()
return assert(loadfile(dir .. "/main.lua"))({dir=dir})
