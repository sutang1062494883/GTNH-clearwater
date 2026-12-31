local Theme = require("theme")
local W = require("widgets")
local C = Theme.C
local M = {}

local periods = {
    {key = "recent", label = "近 1 小时", short = "1h", span = 3600},
    {key = "hour", label = "近 24 小时", short = "24h", span = 86400},
    {key = "day", label = "近 7 天", short = "7d", span = 604800},
}

local function center(dc, r, text)
    W.text(dc, r.x, r.y + math.floor(r.h / 2), r.w, text, C.DIM, C.PANEL, "center")
end

local function frame(dc, ctx, title, accent)
    local r = ctx.L.content
    if r.w < 46 or r.h < 12 then
        center(dc, r, "显示区域过小")
        return
    end
    local wide = not ctx.L.compact and r.w >= 120 and r.h >= 28
    local tiny = ctx.L.tiny or r.h < 17 or r.w < 70
    local margin = wide and 2 or 0
    local pad = wide and 3 or (tiny and 1 or 2)
    local top = wide and 2 or 1
    W.frame(dc, W.rect(r.x + margin, r.y, r.w - 2 * margin, r.h), title, accent)
    return W.rect(r.x + margin + pad, r.y + top, r.w - 2 * (margin + pad), r.h - 2 * top), wide, tiny
end

local function slot(r, i, count, gap)
    local step = (r.w + gap) / count
    local left = math.floor(step * (i - 1))
    return W.rect(r.x + left, r.y, math.floor(step * i) - left - gap, r.h)
end

local function samples(s, period, level)
    local now = s.time or 0
    local points, ordered = {}, true
    for _, sample in ipairs((s.history or {})[period.key] or {}) do
        local t = sample.time
        if t and t >= now - period.span and t <= now then
            if #points > 0 and points[#points].time > t then ordered = false end
            points[#points + 1] = sample
        end
    end
    if not ordered then table.sort(points, function(a, b) return a.time < b.time end) end
    local stats = {count = 0, now = now, start = now - period.span}
    local intervals = {}
    for i, point in ipairs(points) do
        if i > 1 then
            local dt = point.time - points[i - 1].time
            if dt > 0 then intervals[#intervals + 1] = dt end
        end
        local v = point.levels and point.levels[level]
        if type(v) == "number" then
            stats.count = stats.count + 1
            stats.low = math.min(stats.low or v, v)
            stats.high = math.max(stats.high or v, v)
            stats.first, stats.last = stats.first or v, v
        end
    end
    if stats.count > 1 then
        stats.delta = stats.last - stats.first
        if points[1].time < now then stats.start = points[1].time end
    end
    table.sort(intervals)
    stats.gap = 2.5 * (intervals[math.ceil(#intervals / 2)] or period.span)
    return points, stats
end

local function quantity(value, width)
    if value == nil then return "--" end
    local exact = Theme.comma(value)
    if #exact <= width and value == math.floor(value) then return exact end
    return Theme.shortNum(value)
end

local function metrics(dc, r, stats, wide, tiny)
    local delta = stats.delta
    local items = {
        {"最高", stats.high, C.CYAN}, {"最低", stats.low, C.PURPLE},
        {tiny and "净变" or "净变化", delta, delta and delta < 0 and C.RED or C.GREEN},
    }
    for i, item in ipairs(items) do
        local cell = slot(r, i, 3, wide and 2 or 1)
        local prefix = i == 3 and delta and delta > 0 and "+" or ""
        local value = prefix .. quantity(item[2], cell.w - Theme.wlen(item[1]) - #prefix - (wide and 7 or 1))
        dc:fill(cell.x, cell.y, cell.w, cell.h, " ", C.TEXT, C.ROW)
        if wide then
            dc:fill(cell.x, cell.y, 1, cell.h, "▌", item[3], C.ROW)
            W.text(dc, cell.x + 3, cell.y + 1, 6, item[1], C.DIM, C.ROW)
            W.text(dc, cell.x + 10, cell.y + 1, cell.w - 12, value, item[3], C.ROW, "right")
        else
            W.text(dc, cell.x, cell.y, cell.w, item[1] .. " " .. value, item[3], C.ROW, "center")
        end
    end
end

local function age(seconds)
    local t = math.floor(seconds + 0.5)
    if t == 0 then return "现在" end
    if t % 86400 == 0 then return "-" .. math.floor(t / 86400) .. "d" end
    if t >= 3600 then
        local m = math.floor(t / 60) % 60
        return "-" .. math.floor(t / 3600) .. "h" .. (m > 0 and m .. "m" or "")
    end
    if t >= 60 then return "-" .. math.floor(t / 60) .. "m" .. (t % 60 > 0 and (t % 60) .. "s" or "") end
    return "-" .. t .. "s"
end

local function plot(dc, r, points, stats, level, target, wide)
    if stats.count == 0 then return center(dc, r, "此时段暂无库存采样") end
    local labelW = wide and 14 or 9
    local x, y = r.x + labelW + 1, r.y
    local w, h = r.w - labelW - 1, r.h - (wide and 2 or 1)
    local pad = math.max(1, (stats.high - stats.low) * 0.08)
    local low, high = math.max(0, math.floor(stats.low - pad)), math.ceil(stats.high + pad)
    local duration = stats.now - stats.start
    local function yAt(v)
        return math.floor((high - v) / (high - low) * (2 * h - 1) + 0.5)
    end
    local divisions = math.min(4, math.max(1, math.floor((h - 1) / 3)), high - low)
    for i = 0, divisions do
        local row = y + math.floor(i * (h - 1) / divisions + 0.5)
        local value = math.floor(high - (high - low) * i / divisions + 0.5)
        W.text(dc, r.x, row, labelW, quantity(value, labelW), C.DIM, C.PANEL, "right")
        dc:fill(x, row, w, 1, "─", C.LINE, C.PANEL)
    end
    if target and target > 0 and target >= low and target <= high then
        dc:text(x, y + math.floor(yAt(target) / 2), string.rep("── ", math.ceil(w / 3)), C.PURPLE, C.PANEL, w)
    end
    local ticks = math.max(1, math.min(6, math.floor(w / 15), math.floor(duration)))
    for i = 0, ticks do
        local label = age(duration * (ticks - i) / ticks)
        local len = Theme.wlen(label)
        local left = math.max(0, math.min(w - len, math.floor(i * (w - 1) / ticks - len / 2)))
        W.text(dc, x + left, r.y + r.h - 1, len, label, C.DIM, C.PANEL)
    end

    local cells = {}
    local function pixel(col, half)
        local index = math.floor(half / 2) * w + col
        local ch = half % 2 == 0 and "▀" or "▄"
        cells[index] = cells[index] and cells[index] ~= ch and "█" or ch
    end
    local px, py, previous
    for _, point in ipairs(points) do
        local v = point.levels and point.levels[level]
        if type(v) == "number" then
            local cx = math.floor((point.time - stats.start) / duration * (w - 1) + 0.5)
            local cy = yAt(v)
            if previous and point.time - previous <= stats.gap then
                local dx, dy = cx - px, cy - py
                local steps = math.max(dx, math.abs(dy))
                for i = 1, steps - 1 do
                    pixel(px + math.floor(dx * i / steps + 0.5), py + math.floor(dy * i / steps + 0.5))
                end
            end
            pixel(cx, cy)
            px, py, previous = cx, cy, point.time
        else
            previous = nil
        end
    end
    for index, ch in pairs(cells) do
        dc:text(x + index % w, y + math.floor(index / w), ch, C.CYAN, C.PANEL, 1)
    end
    dc:text(x + px, y + math.floor(py / 2), "●", C.GREEN, C.PANEL, 1)
end

function M.charts(dc, ctx)
    local s, st = ctx.snap, ctx.state
    local level, levels = st.level or 1, s.levels or {}
    local selected = levels[level] or {}
    local title = "库存趋势  /  " .. level .. "级 " .. (selected.name or "")
    local r, wide, tiny = frame(dc, ctx, title, C.CYAN)
    if not r then return end
    local h, gap = wide and 3 or 2, tiny and 0 or 1
    local switches = W.rect(r.x, r.y, r.w, h)
    for i = 1, 8 do
        local cell = slot(switches, i, 8, 1)
        local label = i .. "级"
        if wide and levels[i] then label = label .. " " .. (levels[i].name or "") end
        ctx.button(cell, label, "select", i, {selected = i == level})
    end
    local y = r.y + h + gap
    local bw = wide and 17 or (tiny and 6 or 10)
    local tabsX = r.x + r.w - 3 * bw - 2
    local period = st.dim == "day" and periods[3] or (st.dim == "hour" and periods[2] or periods[1])
    for i, option in ipairs(periods) do
        ctx.button(W.rect(tabsX + (i - 1) * (bw + 1), y, bw, h), tiny and option.short or option.label,
            "dim", option.key, {selected = period == option})
    end
    local points, stats = samples(s, period, level)
    local infoW = tabsX - r.x - 1
    local step = math.floor(infoW / (wide and 3 or 2))
    local width = (tiny and infoW or step) - 6
    local cur = "当前 " .. quantity(selected.cur, width)
    local target = "目标 " .. quantity(selected.target, width)
    if tiny then
        W.text(dc, r.x, y, infoW, cur, C.CYAN, C.PANEL)
        W.text(dc, r.x, y + 1, infoW, target, C.PURPLE, C.PANEL)
    else
        W.text(dc, r.x, y + h - 2, step, cur, C.CYAN, C.PANEL)
        W.text(dc, r.x + step, y + h - 2, step, target, C.PURPLE, C.PANEL)
        if wide then W.text(dc, r.x + 2 * step, y + 1, step, "有效采样 " .. stats.count, C.DIM, C.PANEL) end
    end
    local cards = W.rect(r.x, y + h + gap, r.w, wide and 3 or 1)
    metrics(dc, cards, stats, wide, tiny)
    local top = cards.y + cards.h + gap
    plot(dc, W.rect(r.x, top, r.w, r.y + r.h - top), points, stats, level, selected.target, wide)
end

local function paginate(dc, ctx, r, key, total, rowH, navH)
    local per = math.floor(r.h / rowH)
    if total > per then per = math.floor((r.h - navH) / rowH) end
    local pages = ctx.state.pages
    local page, count, first, last = W.paginate(total, pages[key], per)
    pages[key] = page
    local pager = {button = function(rect, label, action, data, opts)
        ctx.button(rect, label, action, data.key, opts)
    end}
    W.pager(dc, pager, W.rect(r.x, r.y + r.h - navH, r.w, navH), key, page, count)
    return first, last
end

local function multiline(dc, r, text, fg, bg)
    local rest = tostring(text or ""):gsub("%s+", " ")
    for i = 1, r.h do
        if i == r.h or Theme.wlen(rest) <= r.w then
            W.text(dc, r.x, r.y + i - 1, r.w, rest, fg, bg)
            break
        end
        local line = Theme.fit(rest, r.w):sub(1, -2)
        W.text(dc, r.x, r.y + i - 1, r.w, line, fg, bg)
        rest = rest:sub(#line + 1)
    end
end

local function logs(dc, ctx, r, wide)
    local rows = ctx.snap.logs or {}
    if #rows == 0 then return center(dc, r, "暂无运行日志") end
    local rowH = wide and 3 or 2
    local first, last = paginate(dc, ctx, r, "logs", #rows, rowH, rowH)
    for i = first, last do
        local y = r.y + (i - first) * rowH
        local bg = W.row(dc, r.x, y, r.w, rowH, i)
        local text = rows[#rows - i + 1]
        if wide and Theme.wlen(text) <= r.w - 4 then
            W.text(dc, r.x + 2, y + 1, r.w - 4, text, C.TEXT, bg)
        else
            multiline(dc, W.rect(r.x + 1, y, r.w - 2, rowH), text, C.TEXT, bg)
        end
    end
end

local function status(dc, x, y, alert, bg)
    local tag, text, fg, badge = Theme.sevCode(alert.sev)
    W.text(dc, x, y, 9, tag .. " " .. text, fg, badge)
    W.text(dc, x + 10, y, 6, alert.active and "发生中" or "已恢复", alert.active and C.YELLOW or C.GREEN, bg)
    W.text(dc, x + 18, y, 6, alert.acked and "已确认" or "未确认", alert.acked and C.DIM or C.BRIGHT, bg)
end

local function alertRow(dc, ctx, r, alert, index, selected)
    local bg = W.row(dc, r.x, r.y, r.w, r.h, index, selected)
    local x, y = r.x + 2, r.y + (r.h == 4 and 1 or 0)
    local source = alert.level and (alert.level .. "级") or "全局"
    local elapsed = age(math.max(0, ctx.snap.time - alert.time))
    status(dc, x, y, alert, bg)
    W.text(dc, x + 26, y, r.w - 40, source, C.CYAN, bg)
    W.text(dc, r.x + r.w - 12, y, 10, elapsed, C.DIM, bg, "right")
    W.text(dc, x, y + 1, r.w - 5, alert.msg, alert.acked and C.DIM or C.TEXT, bg)
    W.text(dc, r.x + r.w - 2, y + 1, 1, ">", C.CYAN, bg)
    if selected then dc:fill(r.x, r.y, 1, r.h, "▌", C.CYAN, bg) end
    ctx.addHit(r, "alert", alert.id, {kind = "row"})
end

local function detail(dc, ctx, r, alert, wide, tiny)
    local h = wide and 3 or 2
    local bottom = r.y + r.h - h
    local x, y, w = r.x, r.y, r.w
    if not wide then ctx.button(W.rect(x, bottom, math.floor(w / 2) - 1, h), "< 返回列表", "back") end
    if not alert then
        center(dc, W.rect(x, y, w, r.h - h), "请选择一条告警")
        return
    end
    local bw = wide and w or math.floor(w / 2)
    ctx.button(W.rect(x + w - bw, bottom, bw, h), alert.acked and "已确认" or "确认此告警", "ack", alert.id,
        {primary = true, disabled = ctx.snap.readonly or alert.acked})
    local gap = tiny and 1 or 2
    if wide then
        W.text(dc, x, y, w, "告警详情  /  #" .. alert.id, C.CYAN, C.PANEL)
        y = y + 2
    end
    status(dc, x, y, alert, C.PANEL)
    if not wide then W.text(dc, x + 25, y, w - 25, "#" .. alert.id, C.DIM, C.PANEL, "right") end
    y = y + gap
    W.text(dc, x, y, w, "时间  " .. Theme.fmtTime(alert.time) .. "    次数  " .. (alert.count or 1), C.TEXT, C.PANEL)
    y = y + gap
    local level = alert.level and (ctx.snap.levels or {})[alert.level]
    local source = alert.level and (alert.level .. "级 " .. (level and level.name or "")) or "全局"
    W.text(dc, x, y, w, "来源  " .. source, C.TEXT, C.PANEL)
    y = y + gap
    W.text(dc, x, y, w, "代码  " .. (alert.code or "-"), C.CYAN, C.PANEL)
    y = y + gap
    if alert.address and alert.address ~= "" then
        W.text(dc, x, y, w, "地址  " .. alert.address, C.DIM, C.PANEL)
        y = y + gap
    end
    if not tiny then
        dc:fill(x, y, w, 1, "─", C.LINE, C.PANEL)
        y = y + 1
    end
    multiline(dc, W.rect(x, y, w, bottom - y), alert.msg, C.BRIGHT, C.PANEL)
end

function M.alerts(dc, ctx)
    local s, st = ctx.snap, ctx.state
    local alerts = s.alerts or {}
    local rows, pending, selected = {}, 0, nil
    for _, alert in ipairs(alerts) do
        if not alert.acked then pending = pending + 1 end
        if not st.unread or not alert.acked then
            rows[#rows + 1] = alert
            if st.alertId == alert.id then selected = #rows end
        end
    end
    local title = (st.unread and "仅未确认" or "告警记录") .. "  /  共 " .. #alerts .. " 条    未确认 " .. pending
    if st.logView then title = "运行日志  /  最新在前"
    elseif st.detail and ctx.L.compact then title = "告警详情" end
    local r, wide, tiny = frame(dc, ctx, title, st.logView and C.CYAN or C.YELLOW)
    if not r then return end
    if st.detail and not wide and not st.logView then return detail(dc, ctx, r, rows[selected], wide, tiny) end
    local h, gap = wide and 3 or 2, tiny and 0 or 1
    local bw = wide and 21 or (tiny and 12 or 16)
    ctx.button(W.rect(r.x, r.y, bw, h), st.logView and "< 返回告警" or "运行日志", "logs", nil, {selected = st.logView})
    local body = W.rect(r.x, r.y + h + gap, r.w, r.h - h - gap)
    if st.logView then return logs(dc, ctx, body, wide) end
    ctx.button(W.rect(r.x + bw + 1, r.y, bw + 2, h), st.unread and "显示全部" or "仅未确认", "unread", nil,
        {selected = st.unread})
    ctx.button(W.rect(r.x + r.w - bw, r.y, bw, h), "确认全部", "ackAll", nil,
        {fg = C.CYAN, disabled = s.readonly or pending == 0})
    if #rows == 0 then return center(dc, body, st.unread and "暂无未确认告警" or "暂无告警记录") end
    local list = W.rect(body.x, body.y, wide and math.floor(body.w * 0.56) or body.w, body.h)
    local rowH = wide and 4 or (tiny and 2 or 3)
    local first, last = paginate(dc, ctx, list, "alerts", #rows, rowH, h)
    if wide then
        local split = list.x + list.w + 1
        dc:fill(split, body.y, 1, body.h, "│", C.LINE, C.PANEL)
        if not selected or selected < first or selected > last then selected = first end
        detail(dc, ctx, W.rect(split + 2, body.y, body.x + body.w - split - 2, body.h), rows[selected], wide, tiny)
    end
    for i = first, last do
        local row = W.rect(list.x, list.y + (i - first) * rowH, list.w, rowH)
        alertRow(dc, ctx, row, rows[i], i, selected == i)
    end
end

return M
