local Layout = {}

Layout.TABS = {
    {id = "overview", name = "总览"},
    {id = "targets", name = "目标"},
    {id = "charts", name = "趋势"},
    {id = "devices", name = "设备"},
    {id = "alerts", name = "告警"},
}

function Layout.isCompact(w, h)
    return w < 120 or h < 40
end

function Layout.compute(w, h)
    w, h = math.max(1, math.floor(w or 160)), math.max(1, math.floor(h or 50))
    local compact = Layout.isCompact(w, h)
    local tiny = w < 70 or h < 22
    local titleH = tiny and 1 or (compact and 2 or 3)
    local tabH = compact and 1 or 3
    local footerH = compact and 1 or 3
    local top = titleH + tabH + 2
    local stopW = tiny and 9 or (compact and 13 or 20)
    local L = {
        W = w, H = h, compact = compact, full = not compact, tiny = tiny,
        title = {x = 1, y = 1, w = w, h = titleH},
        tabBar = {x = 1, y = titleH + 1, w = w, h = tabH},
        estop = {x = math.max(1, w - stopW + 1), y = 1, w = stopW, h = titleH},
        banner = {x = 1, y = top - 1, w = w, h = 1},
        content = {x = 1, y = top, w = w, h = math.max(1, h - footerH - top + 1)},
        footer = {x = 1, y = h - footerH + 1, w = w, h = footerH},
        tabs = {},
    }
    for i, t in ipairs(Layout.TABS) do
        local left = math.floor((i - 1) * w / #Layout.TABS)
        L.tabs[i] = {id = t.id, name = t.name, x = left + 1, y = L.tabBar.y,
            w = math.floor(i * w / #Layout.TABS) - left, h = tabH}
    end
    return L
end

function Layout.modalRect(L, wantW, wantH)
    local w = math.max(1, math.min(L.W - 2, wantW))
    local h = math.max(1, math.min(L.H - (L.tiny and 1 or 2), wantH))
    return {x = math.floor((L.W - w) / 2) + 1, y = math.floor((L.H - h) / 2) + 1, w = w, h = h}
end

function Layout.validate(L)
    for _, name in ipairs({"title", "tabBar", "banner", "content", "footer", "estop"}) do
        local r = L[name]
        if r.x < 1 or r.y < 1 or r.w < 1 or r.h < 1 or r.x + r.w - 1 > L.W or r.y + r.h - 1 > L.H then
            return false, name .. " out of bounds"
        end
    end
    return L.content.y + L.content.h == L.footer.y
end

return Layout
