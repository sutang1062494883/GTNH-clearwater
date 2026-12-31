local Theme = require("theme")
local W = require("widgets")
local C, rect, num = Theme.C, W.rect, Theme.shortNum
local M = {}

local severity = {ok = C.GREEN, warn = C.YELLOW, error = C.RED, idle = C.DIM}
local writes = {start = true, mode = true, scan = true, wireless = true, goal = true,
    enable = true, auto = true, threshold = true, parallel = true, resume = true, config = true}

local function buttons(ctx, r, items)
    for i, b in ipairs(items) do
        local left = math.floor((i - 1) * (r.w + 1) / #items)
        local right = math.floor(i * (r.w + 1) / #items) - 1
        local opts = b[4] or {}
        if ctx.snap.readonly and writes[b[2]] then opts.disabled = true end
        ctx.button(rect(r.x + left, r.y, right - left, r.h), b[1], b[2], b[3], opts)
    end
end

local function split(r, ratio)
    local width = math.floor((r.w - 6) * ratio)
    return rect(r.x + 2, r.y, width, r.h), rect(r.x + width + 4, r.y, r.w - width - 6, r.h)
end

local function band(r, i, count)
    local top = math.floor((i - 1) * r.h / count)
    return rect(r.x, r.y + top, r.w, math.floor(i * r.h / count) - top)
end

local function pct(n)
    return n and num(n) .. "%" or "-"
end

local function stock(t)
    return num(t.cur) .. " / " .. num(t.target)
end

local function meter(dc, x, y, w, value, total, bg, power)
    local ratio = value and (total or 0) > 0 and value / total
    local color = power and ratio and ratio > 1 and C.RED or power and C.YELLOW or C.GREEN
    local labelW = math.min(8, w)
    W.progress(dc, x, y, w - labelW - 1, ratio or 0, {bg = bg, fullFg = color})
    W.text(dc, x + w - labelW, y, labelW, ratio and Theme.progressPercent(ratio) or "-",
        ratio and (ratio >= 1 and color or C.CYAN) or C.DIM, bg, "right")
end

local function source(t)
    return (t.source == "auto" and "ME" or "本地") .. (t.enabled and "开" or "停")
end

local function levelList(dc, ctx, r, editing)
    local st, levels, full = ctx.state, ctx.snap.levels, ctx.L.full
    if editing or full or r.h >= 19 then
        W.frame(dc, r, editing and "分级目标  /  点选编辑" or "八级库存  /  点选查看")
        r = rect(r.x + 1, r.y + 1, r.w - 2, r.h - 2)
    end
    local nameW = r.w >= 65 and 17 or 13
    local qtyW = 17
    local statusW = r.w >= 60 and 11 or 8
    local qtyX = r.x + nameW + 1
    local statusX = qtyX + qtyW + 1
    local endX = statusX + statusW + 1
    local free = r.x + r.w - endX - 1
    local function cells(y, bg, t, i, oneLine)
        local color = t and severity[t.severity] or C.DIM
        local title = t and ((i == st.level and ">" or " ") .. i .. " " .. (t.name or "")) or "   工艺"
        W.text(dc, r.x, y, nameW, title, t and C.BRIGHT or C.DIM, bg)
        W.text(dc, qtyX, y, qtyW, t and stock(t) or "库存 / 生效目标", t and C.BRIGHT or C.DIM, bg, "right")
        W.text(dc, statusX, y, statusW, t and t.status or "状态", color, bg, "center")
        if editing then
            W.text(dc, endX, y, free, t and source(t) or "来源", t and t.enabled and C.CYAN or C.DIM, bg)
            if free >= 20 then
                W.text(dc, endX + 8, y, free - 8, t and ("重启 " .. pct(t.restart)) or "重启线", C.DIM, bg, "right")
            end
        elseif not oneLine then
            if t then meter(dc, endX, y, free, t.cur, t.target, bg)
            else W.text(dc, endX, y, free, "库存进度", C.DIM, bg) end
        else
            W.text(dc, endX, y, free, t and t.reason or "原因", t and C.TEXT or C.DIM, bg)
        end
    end
    local rows = rect(r.x, r.y + 1, r.w, r.h - 1)
    if rows.h < 16 and rows.h > 8 then
        W.text(dc, r.x, r.y + r.h - 1, r.w, editing and "点选等级编辑目标" or "点选等级查看调度原因", C.CYAN, C.PANEL, "center")
        rows.h = rows.h - 1
    end
    cells(r.y, C.PANEL, nil, nil, rows.h < 16)
    for i = 1, 8 do
        local b, t = band(rows, i, 8), levels[i]
        local bg = W.row(dc, b.x, b.y, b.w, b.h, i, i == st.level)
        local y = b.y + (b.h >= 5 and 1 or 0)
        cells(y, bg, t, i, rows.h < 16)
        if rows.h >= 16 then
            local yy = y + (b.h >= 4 and 2 or 1)
            if editing then
                W.text(dc, b.x + 3, yy, b.w - 4, "设定 " .. num(t.goal) .. "    保底 " .. num(t.min) ..
                    "    并行预算 " .. ((t.limit or 0) > 0 and num(t.limit) or "自动"), C.DIM, bg)
            else
                local info = "运行 " .. t.active .. "/" .. t.count .. "   " .. num(t.power) .. " EU/t"
                local tail = b.w >= 65 and 28 or 0
                W.text(dc, b.x + 3, yy, b.w - tail - 4, t.reason, C.TEXT, bg)
                if tail > 0 then W.text(dc, b.x + b.w - tail, yy, tail - 1, info, C.DIM, bg, "right") end
            end
        end
        if not full or st.level ~= i then ctx.addHit(b, "select", i, {kind = "row"}) end
    end
end

local function levelDetail(dc, ctx, r, editing)
    local i, full = ctx.state.level or 1, ctx.L.full
    local t = ctx.snap.levels[i]
    local fg = severity[t.severity] or C.DIM
    W.frame(dc, r, Theme.fit(i .. " 级  /  " .. (t.name or ""), r.w - 21))
    W.text(dc, r.x + r.w - 16, r.y, 14, " " .. t.status .. " ", fg, C.PANEL, "right")
    local x, w = r.x + 2, r.w - 4
    local suspended = (t.remaining or 0) > 0
    local links = {{"库存趋势", "chart", i, {fg = C.CYAN}}}
    if not full then table.insert(links, 1, {"< 列表", "back"}) end
    local groups = {links}
    if editing then
        local auto = t.source == "auto"
        local goal = {"设置目标量", "goal", i, {primary = true}}
        local enable = {t.enabled and "停用目标" or "启用目标", "enable", i, {fg = t.enabled and C.YELLOW or C.GREEN}}
        local follow = {auto and "已跟随 ME" or "跟随 ME", "auto", i, {disabled = auto}}
        local threshold = {"重启阈值", "threshold", i, {fg = t.custom and C.PURPLE or C.CYAN}}
        local parallel = {"单机并行预算", "parallel", i}
        local resume = {"解除挂起", "resume", i, {disabled = not suspended, fg = C.YELLOW}}
        groups = full and {{goal, enable}, {follow, threshold}, {parallel, resume}, links}
            or {{goal, enable, follow}, {threshold, parallel, resume}, links}
    else
        table.insert(links, full and 1 or 2, {ctx.snap.readonly and "查看目标" or "编辑目标", "target", i, {primary = true}})
    end
    local bh = (not editing or r.h >= 28) and 3 or r.h >= 15 and 2 or 1
    local gap = r.h >= 24 and 1 or 0
    local top = r.y + r.h - 1 - #groups * bh - (#groups - 1) * gap
    for j, items in ipairs(groups) do buttons(ctx, rect(x, top + (j - 1) * (bh + gap), w, bh), items) end
    if editing then
        top = top - 2
        W.text(dc, x, top, w, "停用目标后仍允许上游保底。", C.YELLOW, C.PANEL)
        W.text(dc, x, top + 1, w, "并行仅用于估算，不下发；0 表示自动。", C.DIM, C.PANEL)
    end
    local area = rect(x, r.y + 1, w, top - r.y - 1)
    local wait = suspended and ("挂起 " .. Theme.fmtTime(t.remaining) .. "  ") or ""
    local goal = editing and Theme.comma(t.goal) or num(t.goal)
    local limit = (t.limit or 0) > 0 and Theme.comma(t.limit) or "自动"
    local lines = {
        {wait .. (t.reason or ""), fg},
        {"库存 / 生效目标   " .. stock(t) .. " L", C.BRIGHT},
        {source(t) .. "  设定 " .. goal .. "  保底 " .. num(t.min), C.TEXT},
        {"重启 " .. pct(t.restart) .. (t.custom and " 独立" or " 默认") .. "   单机预算 " .. limit, C.CYAN},
        {"计划 " .. num(t.parallel) .. "   实测 " .. num(t.actual) .. "   成功率 " .. pct(t.success), C.TEXT},
    }
    if area.h >= 7 then
        table.insert(lines, 3, {"meter"})
        lines[#lines + 1] = {"运行 " .. t.active .. "/" .. t.count .. "   许可 " .. t.allowed .. "   " .. num(t.power) .. " EU/t", C.DIM}
    end
    for j, line in ipairs(lines) do
        local y = area.y + math.floor((j - 0.5) * area.h / #lines)
        if line[1] == "meter" then meter(dc, x, y, w, t.cur, t.target, C.PANEL)
        else W.text(dc, x, y, w, line[1], line[2], C.PANEL) end
    end
end

local function dispatch(dc, ctx, r)
    local s, full = ctx.snap, ctx.L.full
    local mode = s.full and "全力" or "库存"
    local controls = {
        {s.running and "停止调度" or "启动调度", "start", nil, {primary = not s.running, danger = s.running}},
        {s.full and "切至库存" or "切至全力", "mode"},
    }
    local power = num(s.used) .. " / " .. num(s.budget) .. " EU/t"
    local fg = s.locked and C.RED or s.running and C.GREEN or C.YELLOW
    if not full then
        local share = math.min(29, math.floor(r.w * 0.55))
        W.text(dc, r.x, r.y, r.w - share - 1, mode .. "  " .. s.reason, fg)
        W.text(dc, r.x + r.w - share, r.y, share, power, C.CYAN, C.BG, "right")
        buttons(ctx, rect(r.x, r.y + 1, r.w, r.h - 1), controls)
        return
    end
    W.frame(dc, r, "调度  /  " .. mode .. "模式")
    local x, y, w = r.x + 2, r.y + 2, r.w - 4
    W.text(dc, x, y, w, s.reason, fg, C.PANEL)
    W.text(dc, x, y + 2, w, "分配 / 预算   " .. power, C.BRIGHT, C.PANEL)
    meter(dc, x, y + 3, w, s.used, s.budget, C.PANEL, true)
    W.text(dc, x, y + 4, w, "扫描 " .. num(s.power) .. " EU/t   预算 " .. pct(s.powerPercent), C.DIM, C.PANEL)
    W.text(dc, x, y + 6, w, "净水厂 " .. (s.plant and "运行中" or "未运行") .. "    ME " .. (s.me and "可读" or "不可读"),
        s.plant and s.me and C.GREEN or C.YELLOW, C.PANEL)
    buttons(ctx, rect(x, r.y + r.h - 4, w, 3), controls)
end

function M.overview(dc, ctx)
    local r = ctx.L.content
    if ctx.L.full then
        local list, side = split(r, 0.63)
        local h = r.h >= 35 and 16 or 14
        levelList(dc, ctx, list, false)
        dispatch(dc, ctx, rect(side.x, side.y, side.w, h))
        levelDetail(dc, ctx, rect(side.x, side.y + h + 1, side.w, side.h - h - 1), false)
    elseif ctx.state.detail then
        levelDetail(dc, ctx, r, false)
    else
        local h = 3
        dispatch(dc, ctx, rect(r.x, r.y, r.w, h))
        levelList(dc, ctx, rect(r.x, r.y + h, r.w, r.h - h), false)
    end
end

function M.targets(dc, ctx)
    local r = ctx.L.content
    if ctx.L.full then
        local list, detail = split(r, 0.54)
        levelList(dc, ctx, list, true)
        levelDetail(dc, ctx, detail, true)
    elseif ctx.state.detail then
        levelDetail(dc, ctx, r, true)
    else
        levelList(dc, ctx, r, true)
    end
end

local kinds = {plant = "净水厂", unit = "净化单元", energy = "能源", requester = "ME 维护器", me = "ME 接口", modem = "网卡"}

local function deviceName(d)
    local name = d.label or kinds[d.kind] or d.name or "未知设备"
    if (d.level or 0) > 0 and not name:match("^T%d") then return "T" .. d.level .. "  " .. name end
    return name
end

local function deviceStatus(d)
    if d.kind == "me" and d.active ~= nil then return d.active and "可读" or "不可读", d.active and C.GREEN or C.RED end
    if d.kind == "modem" and d.active ~= nil then return d.active and "广播开启" or "广播关闭", d.active and C.GREEN or C.DIM end
    if d.active then return "运行中", C.GREEN end
    if d.active == false then return "未运行", C.DIM end
    if d.kind == "unit" or d.kind == "plant" then return "状态未知", C.YELLOW end
    return "已发现", C.CYAN
end

local function permit(d)
    if d.allowed == nil then return "-" end
    return d.allowed and "允许" or "禁止"
end

local function deviceList(dc, ctx, r)
    local devices, st, full = ctx.snap.devices, ctx.state, ctx.L.full
    if full then
        W.frame(dc, r, "设备列表  /  " .. #devices .. " 台")
        r = rect(r.x + 1, r.y + 1, r.w - 2, r.h - 2)
    end
    local h = full and 3 or r.h >= 10 and 2 or 1
    local per = math.floor(r.h / h)
    if #devices > per then per = per - 1 end
    local page, pages, first, last = W.paginate(#devices, st.pages.devices, per)
    st.pages.devices = page
    if pages > 1 then
        local y = r.y + r.h - h
        ctx.button(rect(r.x, y, 13, h), "< 上页", "page.prev", "devices", {disabled = page == 1})
        ctx.button(rect(r.x + r.w - 13, y, 13, h), "下页 >", "page.next", "devices", {disabled = page == pages})
        W.text(dc, r.x + 13, y + math.floor((h - 1) / 2), r.w - 26, page .. " / " .. pages, C.DIM, C.PANEL, "center")
    end
    if #devices == 0 then
        W.text(dc, r.x, r.y + math.floor(r.h / 2), r.w, "暂无设备，请检查连接后重扫", C.YELLOW, C.PANEL, "center")
        st.device = 1
        return
    end
    if not st.device or st.device < first or st.device > last then st.device = first end
    for i = first, last do
        local d, selected = devices[i], i == st.device
        local status, fg = deviceStatus(d)
        local b = rect(r.x, r.y + (i - first) * h, r.w, h)
        local bg = W.row(dc, b.x, b.y, b.w, b.h, i, selected)
        local y = b.y + math.floor((h - 1) / 2)
        local tail = b.w >= 62 and 39 or 21
        W.text(dc, b.x, y, b.w - tail - 1, (selected and ">" or " ") .. i .. "  " .. deviceName(d), C.BRIGHT, bg)
        local x = b.x + b.w - tail
        W.text(dc, x, y, 11, status, fg, bg)
        if tail == 39 then W.text(dc, x + 12, y, 16, d.power and num(d.power) .. " EU/t" or "许可 " .. permit(d), C.DIM, bg) end
        W.text(dc, b.x + b.w - 9, y, 8, string.sub(d.address or "-", 1, 8), C.DIM, bg, "right")
        if not selected then ctx.addHit(b, "device", i, {kind = "row"})
        elseif d.address then ctx.addHit(b, "address", i, {kind = "row"}) end
    end
end

local function deviceDetail(dc, ctx, r)
    local index = ctx.state.device
    local d, full = ctx.snap.devices[index], ctx.L.full
    if full then
        W.frame(dc, r, "设备详情")
        r = rect(r.x + 2, r.y + 1, r.w - 4, r.h - 2)
    else
        dc:fill(r.x, r.y, r.w, r.h, " ", C.TEXT, C.PANEL)
    end
    if not d then return end
    local status, color = deviceStatus(d)
    local bh = full and 3 or 1
    local lines = {
        {"#" .. index .. "  " .. deviceName(d), C.BRIGHT},
        {status .. "   许可 " .. permit(d), color},
        {d.kind == "unit" and ("预算 " .. num(d.estimate) .. " EU/t   并行 " .. num(d.parallel) .. "   成功率 " .. pct(d.success))
            or d.kind == "energy" and ("可用功率  " .. num(d.power) .. " EU/t") or "", C.TEXT},
        {d.reason or (d.progress and ("工作进度  " .. d.progress .. " / " .. d.duration .. " 刻")) or "", C.DIM},
    }
    if full or r.h >= 7 then
        table.insert(lines, 2, {d.name or "-", C.DIM})
        lines[#lines + 1] = {d.address or "-", C.CYAN}
    end
    for j, line in ipairs(lines) do
        local y = r.y + math.floor((j - 0.5) * (r.h - bh) / #lines)
        W.text(dc, r.x, y, r.w, line[1], line[2], C.PANEL)
    end
    local label = #lines == 4 and d.address and (d.address .. "  地址 >") or "查看完整地址"
    buttons(ctx, rect(r.x, r.y + r.h - bh, r.w, bh), {{label, "address", index, {disabled = not d.address, fg = C.CYAN}}})
end

local function deviceTools(dc, ctx, r)
    local s, full = ctx.snap, ctx.L.full
    local scan = {"重扫设备", "scan"}
    local wireless = {s.wireless and "关闭广播" or "开启广播", "wireless", nil, {fg = s.wireless and C.YELLOW or C.GREEN}}
    local settings = {"运行设置", "settings", true, {primary = true}}
    if not full then
        buttons(ctx, r, {scan, wireless, settings})
        return
    end
    W.frame(dc, r, "连接与控制")
    local x, y, w = r.x + 2, r.y + 2, r.w - 4
    W.text(dc, x, y, w, "网卡 " .. (s.modem and "在线" or "离线") .. "    无线广播 " .. (s.wireless and "开启" or "关闭"),
        s.modem and C.CYAN or C.YELLOW, C.PANEL)
    buttons(ctx, rect(x, y + 2, w, 3), {scan, wireless})
    buttons(ctx, rect(x, y + 6, w, 3), {settings})
end

local settings = {
    {"percent", "默认重启线", "%", "未设独立阈值的等级使用此库存比例重启。"},
    {"powerPercent", "功率预算", "%", "压低预算前，请按机器实际并行上限填写各级单机预算。"},
    {"timeout", "启动超时", " 秒", "获得许可后等待机器启动的时间。"},
    {"retry", "重试次数", " 次", "启动失败时允许的重试次数。"},
    {"pause", "挂起时间", " 秒", "重试用尽后暂停调度该等级的时间。"},
}

local function configPage(dc, ctx, r)
    local full = ctx.L.full
    local pad, h = full and 5 or 2, full and 3 or 1
    W.frame(dc, r, "运行设置")
    local x, w = r.x + pad, r.w - 2 * pad
    local area = rect(x, r.y + 1, w, r.h - h - 2)
    for i, setting in ipairs(settings) do
        local b = band(area, i, #settings)
        local value = tostring(ctx.snap[setting[1]] or "-") .. setting[3]
        local bw = full and 21 or 11
        local yy = b.y + math.floor((b.h - h) / 2)
        W.text(dc, x, yy + (full and 1 or 0), 15, setting[2], C.BRIGHT, C.PANEL)
        W.text(dc, x + 16, yy + (full and 1 or 0), 14, value, C.CYAN, C.PANEL)
        if full then W.text(dc, x + 32, yy + 1, w - bw - 34, setting[4], C.DIM, C.PANEL)
        elseif b.h >= 3 then W.text(dc, x, yy + 1, w - bw - 1, setting[4], C.DIM, C.PANEL) end
        buttons(ctx, rect(x + w - bw, yy, bw, h), {{"修改", "config", setting[1]}})
    end
    buttons(ctx, rect(x, area.y + area.h, w, h), {{"< 返回设备", "settings", false, {fg = C.CYAN}}})
end

function M.devices(dc, ctx)
    local r = ctx.L.content
    if ctx.state.settings then
        configPage(dc, ctx, r)
    elseif ctx.L.full then
        local list, side = split(r, 0.56)
        deviceList(dc, ctx, list)
        deviceDetail(dc, ctx, rect(side.x, side.y, side.w, side.h - 13))
        deviceTools(dc, ctx, rect(side.x, side.y + side.h - 12, side.w, 12))
    else
        local top, bottom = r.h >= 19 and 2 or 1, r.h >= 19 and 7 or 5
        deviceTools(dc, ctx, rect(r.x, r.y, r.w, top))
        deviceList(dc, ctx, rect(r.x, r.y + top, r.w, r.h - top - bottom))
        deviceDetail(dc, ctx, rect(r.x, r.y + r.h - bottom, r.w, bottom))
    end
end

return M
