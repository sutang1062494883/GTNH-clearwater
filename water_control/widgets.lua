local Theme = require("theme")
local Layout = require("layout")
local C = Theme.C
local W = {}

function W.text(dc, x, y, w, text, fg, bg, align)
    w = math.floor(w)
    if w <= 0 then return end
    local str = Theme.fit(text, w)
    local offset = 0
    if align == "right" then offset = w - Theme.wlen(str)
    elseif align == "center" then offset = math.floor((w - Theme.wlen(str)) / 2) end
    dc:text(x + math.max(0, offset), y, str, fg or C.TEXT, bg or C.BG, w)
end

function W.button(dc, r, label, opts)
    opts = opts or {}
    local bg, fg = opts.bg or C.BTN, opts.fg or C.TEXT
    if opts.selected then bg, fg = C.SEL, C.CYAN end
    if opts.primary then bg, fg = C.CYAN, C.BG end
    if opts.danger then bg, fg = C.DANGER, C.WHITE end
    if opts.disabled then bg, fg = C.PANEL, C.DIM end
    local h = r.h or 2
    dc:fill(r.x, r.y, r.w, h, " ", fg, bg)
    local text = tostring(label or "")
    if dc.depth == 1 then
        if opts.disabled then text = "-" .. text
        elseif opts.selected then text = ">" .. text
        elseif opts.danger then text = "!" .. text
        elseif Theme.wlen(text) + 2 <= r.w then text = "[" .. text .. "]" end
    end
    W.text(dc, r.x, r.y + math.floor((h - 1) / 2), r.w, text, fg, bg, "center")
end

function W.frame(dc, r, title, accent)
    dc:box(r.x, r.y, r.w, r.h, C.LINE, C.PANEL, C.PANEL)
    if title then W.text(dc, r.x + 2, r.y, r.w - 4, " " .. title .. " ", accent or C.CYAN, C.PANEL) end
end

function W.rect(x, y, w, h)
    return {x = x, y = y, w = w, h = h}
end

function W.pager(dc, ctx, r, key, page, count)
    if count <= 1 then return end
    local bw = math.min(13, math.floor(r.w / 4))
    ctx.button(W.rect(r.x, r.y, bw, r.h), "< 上页", "page.prev", {key = key}, {disabled = page == 1})
    ctx.button(W.rect(r.x + r.w - bw, r.y, bw, r.h), "下页 >", "page.next", {key = key}, {disabled = page == count, fg = C.CYAN})
    W.text(dc, r.x + bw, r.y + math.floor((r.h - 1) / 2), r.w - 2 * bw, page .. "  /  " .. count, C.DIM, C.PANEL, "center")
end

function W.panel(dc, r, title, opts)
    local accent = opts and (opts.accent or opts.titleFg) or C.CYAN
    local top = Layout.isCompact(dc.w, dc.h) and 1 or 2
    dc:fill(r.x, r.y, r.w, 1, " ", C.TEXT, C.PANEL)
    dc:text(r.x, r.y, "▌", accent, C.PANEL, 1)
    W.text(dc, r.x + 2, r.y, r.w - 3, title, accent, C.PANEL)
    return {x = r.x + 2, y = r.y + top, w = r.w - 4, h = r.h - top - 1}
end

function W.row(dc, x, y, w, h, index, selected)
    local bg = selected and C.SEL or (index % 2 == 0 and C.PANEL or C.BG)
    dc:fill(x, y, w, h, " ", C.TEXT, bg)
    return bg
end

function W.progress(dc, x, y, w, ratio, opts)
    w = math.floor(w)
    if w <= 0 then return end
    opts = opts or {}
    ratio = tonumber(ratio) or 0
    local fg = ratio >= 1 and (opts.fullFg or C.GREEN) or (opts.fg or C.CYAN)
    local bg = opts.bg or C.BG
    local used = math.floor(w * math.min(1, math.max(0, ratio)) + 0.5)
    if used > 0 then dc:fill(x, y, used, 1, "━", fg, bg) end
    if used < w then dc:fill(x + used, y, w - used, 1, "─", dc.depth == 1 and C.DIM or C.LINE, bg) end
end

function W.paginate(total, page, perPage)
    perPage = math.max(1, math.floor(perPage))
    local pages = math.max(1, math.ceil(total / perPage))
    local p = math.min(pages, math.max(1, math.floor(page or 1)))
    return p, pages, (p - 1) * perPage + 1, math.min(total, p * perPage)
end

function W.list(dc, ctx, r, rows, opts)
    opts = opts or {}
    local top = r.y + (opts.header and 1 or 0)
    local bottom = math.min(r.y + r.h - 1, opts.maxBottom or math.huge)
    local stop = bottom - (opts.noPager and 0 or 2)
    local rowH = math.max(1, opts.rowH or 2)
    local per = math.max(1, math.floor((stop - top + 1) / rowH))
    local key = opts.pageKey or "list"
    local p, pages, first, last = W.paginate(#rows, ctx.state.pages[key] or opts.page, per)
    ctx.state.pages[key] = p
    if type(opts.header) == "function" then opts.header(dc, r.x, r.y, r.w)
    elseif opts.header then W.text(dc, r.x, r.y, r.w, opts.header, C.DIM) end
    if #rows == 0 then
        W.text(dc, r.x, math.floor((top + stop) / 2), r.w, opts.emptyText or "暂无数据", C.DIM, C.BG, "center")
    end
    for i = first, last do
        local y = top + (i - first) * rowH
        if y + rowH - 1 <= stop then opts.drawRow(dc, i, rows[i], r.x, y, r.w, rowH) end
    end
    if not opts.noPager and pages > 1 then
        local w = math.min(12, math.floor(r.w / 4))
        local y = bottom - 1
        ctx.button({x = r.x, y = y, w = w, h = 2}, "< 上页", "page.prev", {key = key}, {disabled = p == 1})
        ctx.button({x = r.x + r.w - w, y = y, w = w, h = 2}, "下页 >", "page.next", {key = key}, {disabled = p == pages})
        W.text(dc, r.x + w, y, r.w - 2 * w, p .. " / " .. pages, C.DIM, C.BG, "center")
    end
    return {page = p, pages = pages, first = first, last = last, perPage = per}
end

function W.modalBox(dc, ctx, width, height, title, opts)
    local r = Layout.modalRect(ctx.L, width, height)
    ctx.addHit({x = 1, y = 1, w = ctx.W, h = ctx.H}, "modal.block", nil, {kind = "blocker"})
    local fg = opts and opts.danger and C.RED or C.CYAN
    dc:box(r.x, r.y, r.w, r.h, C.BTN, C.BG)
    dc:fill(r.x, r.y, r.w, 1, " ", fg, C.PANEL)
    W.text(dc, r.x + 2, r.y, r.w - 10, title, fg, C.PANEL)
    W.text(dc, r.x + r.w - 7, r.y, 5, "[Esc]", C.DIM, C.PANEL)
    ctx.addHit({x = r.x + r.w - 8, y = r.y, w = 8, h = 1}, "modal.close")
    return r
end

function W.confirmBody(dc, ctx, r, m)
    for i, line in ipairs(m.lines or {}) do
        W.text(dc, r.x + 2, r.y + i + 1, r.w - 4, line, i == 1 and C.BRIGHT or C.DIM)
    end
    local w = math.floor((r.w - 5) / 2)
    local y = r.y + r.h - 3
    ctx.button({x = r.x + 2, y = y, w = w, h = 2}, "取消  Esc", "confirm.cancel")
    ctx.button({x = r.x + r.w - w - 2, y = y, w = w, h = 2}, (m.accept or "确定") .. "  Enter", "confirm.ok", nil,
        {primary = not m.danger, danger = m.danger})
end

local keys = {"7", "8", "9", "back", "4", "5", "6", "clear", "1", "2", "3", "K", "0", ".", "M", "G"}
function W.numpadBody(dc, ctx, r, m)
    local x, w = r.x + 2, r.w - 4
    local y = r.y + 1
    local hint = m.err or ("当前值  " .. m.hint)
    W.text(dc, x, y, w, hint, m.err and C.RED or C.DIM)
    W.text(dc, x, y + 1, w, m.text .. "_", C.BRIGHT, C.BG, "right")
    local keyH = math.floor((r.h - 6) / 4)
    local step = math.floor((w + 1) / 4)
    for i, key in ipairs(keys) do
        local col, row = (i - 1) % 4, math.floor((i - 1) / 4)
        local left = col * step
        local label = key == "back" and "退格" or key == "clear" and "清空" or key
        ctx.button({x = x + left, y = y + 2 + row * keyH, w = col == 3 and w - left or step - 1, h = keyH},
            label, "numpad.key", key, {fg = col == 3 and C.YELLOW or C.TEXT, bg = row % 2 == 1 and C.PANEL or C.BTN})
    end
    local by = r.y + r.h - 3
    local half = math.floor((w - 1) / 2)
    ctx.button({x = x, y = by, w = half, h = 2}, "取消  Esc", "numpad.cancel")
    ctx.button({x = x + half + 1, y = by, w = w - half - 1, h = 2}, "确定  Enter", "numpad.ok", nil, {primary = true})
end

function W.toast(dc, L, toast)
    if not toast then return end
    local bg = ({ok = C.OK_BG, warn = C.WARN_BG, error = C.DANGER})[toast.sev] or C.SEL
    dc:fill(1, L.H, L.W, 1, " ", C.WHITE, bg)
    W.text(dc, 2, L.H, L.W - 2, toast.text, C.WHITE, bg, "center")
end

return W
