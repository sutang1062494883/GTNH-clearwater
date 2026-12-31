local component = require("component")
local fs = require("filesystem")
local shell = require("shell")
local remote = "https://raw.githubusercontent.com/sutang1062494883/GTNH-clearwater/master/water_control/"
local files = {"config.lua", "utils.lua", "ui_config.lua", "report.lua", "persistence.lua", "machine.lua", "fluid.lua",
    "net.lua", "sync.lua", "alert.lua", "scheduler.lua", "controller.lua", "water_pages.lua", "water_analysis.lua",
    "dashboard.lua", "render.lua", "vram.lua", "layout.lua", "theme.lua", "widgets.lua", "main.lua", "monitor.lua", "start.lua"}
local source = (shell.getRunningProgram and shell.getRunningProgram() or ""):match("^(.*)/[^/]+$") or shell.getWorkingDirectory()
local dest = (shell.getWorkingDirectory() .. "/water_control_v5.0"):gsub("/+", "/")
local stage = dest .. ".installing"
local function check(dir)
    for _, name in ipairs(files) do assert(loadfile(dir .. "/" .. name)) end
    assert(assert(loadfile(dir .. "/config.lua"))().CONFIG.VERSION == "5.0", "版本不一致")
end
local function launchers()
    print("主控端: " .. dest .. "/start.lua")
    print("只读端: " .. dest .. "/monitor.lua")
end
if fs.exists(dest) then
    check(dest)
    print("已安装净水总控 v5.0")
    launchers()
    return
end
local offline = fs.exists(source .. "/controller.lua")
if not offline then assert(component.isAvailable("internet"), "请使用完整离线包或接入因特网卡") end
assert(not fs.exists(stage), "请先检查上次未完成的安装：" .. stage)
assert(fs.makeDirectory(stage))
local function install()
    for i, name in ipairs(files) do
        local path = stage .. "/" .. name
        print(string.format("%02d/%02d  %s", i, #files, name))
        if offline then
            assert(fs.copy(source .. "/" .. name, path))
        else
            assert(shell.execute('wget ' .. remote .. name .. ' "' .. path .. '"'))
        end
        assert(loadfile(path))
    end
    check(stage)
    assert(fs.rename(stage, dest))
end
local ok, err = pcall(install)
if not ok then
    for _, name in ipairs(files) do pcall(fs.remove, stage .. "/" .. name) end
    pcall(fs.remove, stage)
    error("净水总控安装失败：" .. tostring(err), 0)
end
launchers()
