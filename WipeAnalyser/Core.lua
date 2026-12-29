-- Wipe Analyser: shows who died, what killed them and who failed a mechanic, from logs saved by the updater.
-- It reads no live combat data, so Midnight's combat addon limits don't apply.
local DIFF = { [1] = "LFR", [3] = "Normal", [4] = "Heroic", [5] = "Mythic" }
local TABS = { { "wrong", "What went wrong" }, { "deaths", "Deaths" }, { "mistakes", "Mistakes" }, { "players", "Players" }, { "pulls", "Pulls" } }
local ROW, WIDTH = 20, 700
local RED, YELLOW, GREEN, GREY = "ff5050", "ffd100", "40ff40", "9d9d9d"
local LIST = { 0, 52, 190 }              -- time, player, text
local TABLE = { 0, 190, 290, 390, 500 }  -- name and four numbers
local PLAYERS = { 0, 180, 270, 400, 500, 600 }
local state = { night = 1, boss = 1, pull = 1, tab = "wrong" }
local frame, rows, Refresh = nil, {}, nil
local nights

local function Short(n)
    if n >= 1e6 then return string.format("%.2fm", n / 1e6) end
    if n >= 1000 then return string.format("%.0fk", n / 1000) end
    return string.format("%.0f", n)
end
local function Time(s) return string.format("%d:%02d", math.floor(s / 60), math.floor(s % 60)) end
local function C(color, text) return "|cff" .. color .. text .. "|r" end
-- A mechanic's name as a link, so the game's tooltip shows when the mouse is over it.
local function M(name)
    local ids = WipeAnalyserData.spells and WipeAnalyserData.spells[name]
    return ids and "|Haddon:WipeAnalyser:" .. name .. "|h" .. name .. "|h" or name
end
local function Plural(n, word) return n .. " " .. word .. (n == 1 and "" or "s") end

local function Who(f, i)
    local p = f.who[i]
    if not p then return "Raid" end
    local c = RAID_CLASS_COLORS and RAID_CLASS_COLORS[p[2]:upper()]
    return c and C(string.format("%02x%02x%02x", c.r * 255 + 0.5, c.g * 255 + 0.5, c.b * 255 + 0.5), p[1]) or p[1]
end

local WEEKDAY = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }
local function Night(n)
    local y, m, d = n:match("(%d+)-(%d+)-(%d+)")
    return WEEKDAY[tonumber(date("%w", time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 }))) + 1] .. " " .. n
end
local function BossName(f) return f.name .. " (" .. (DIFF[f.diff] or "?") .. ")" end

-- The last raid nights, newest first, each with its pulls. The first entry holds all of them.
local function Nights()
    if nights then return nights end
    nights = {}
    if not WipeAnalyserData then return nights end
    local all, byNight = { fights = {} }, {}
    for _, f in ipairs(WipeAnalyserData.fights) do
        local n = byNight[f.night]
        if not n and #nights < (WipeAnalyserData.nights or 5) then
            n = { night = f.night, fights = {} }
            byNight[f.night] = n
            nights[#nights + 1] = n
        end
        if n then
            n.fights[#n.fights + 1] = f
            all.fights[#all.fights + 1] = f
        end
    end
    -- Pulls count from 1 for each boss on each night.
    for _, n in ipairs(nights) do
        local count = {}
        for i = #n.fights, 1, -1 do
            local f = n.fights[i]
            local key = BossName(f)
            count[key] = (count[key] or 0) + 1
            f.no = count[key]
        end
    end
    all.label = string.format("All %d nights", #nights)
    table.insert(nights, 1, all)
    return nights
end

-- The bosses pulled in the chosen nights. The first entry stands for all of them.
local function Bosses()
    local n, list, byName = Nights()[state.night], { { name = "All bosses" } }, {}
    for _, f in ipairs(n and n.fights or {}) do
        local name = BossName(f)
        if not byName[name] then
            byName[name] = { name = name, id = f.id, fights = {} }
            list[#list + 1] = byName[name]
        end
        table.insert(byName[name].fights, f)
    end
    return list
end

-- Pulls of the chosen night and boss. The first entry stands for all of them.
local function Pulls()
    local n, b, list = Nights()[state.night], Bosses()[state.boss], { "all" }
    for _, f in ipairs(b and b.fights or n and n.fights or {}) do list[#list + 1] = f end
    return list
end
local function Result(f)
    if f.kill then return C(GREEN, "Kill") end
    return C(RED, string.format("Wipe %.0f%%", f.pct))
end

-- Once this many players are dead the pull is lost, and people often die on purpose.
local function EndOfTry(f)
    local d = not f.kill and f.deaths[WipeAnalyserData.cutoff or 5]
    return d and d.t or math.huge
end

local function DidKill(f, m)
    for _, d in ipairs(f.deaths) do
        if d.p == m.p and d.t >= m.t - 0.5 and d.t - m.t <= 6 then
            for _, x in ipairs(d.x) do if x[1] == m.n then return true end end
        end
    end
end

-- Mistakes made while the pull could still be won.
local function Mistakes(f)
    local list, stop = {}, EndOfTry(f)
    for _, m in ipairs(f.bad) do if m.t <= stop then list[#list + 1] = m end end
    return list
end
local function IsOwn(m) return m.v == "avoid" and m.p > 0 end

-- A death was avoidable if an avoidable mechanic gave the last hit or at least a quarter of the damage.
-- Returns "own" for the player's mistake, "raid" when the raid failed, or nil.
local function Avoidable(f, d)
    local share, kind, name = 0, nil, nil
    for _, x in ipairs(d.x) do
        for _, m in ipairs(f.bad) do
            if m.n == x[1] and m.v ~= "maybe" and (m.p == d.p or m.p == 0) and m.t <= d.t + 0.5 and m.t >= d.t - d.w - 2 then
                share = share + (x[1] == d.by and d.d or x[2])
                name = name or m.n -- the biggest one, as the list is sorted by damage
                if m.p > 0 then kind = "own" else kind = kind or "raid" end
                break
            end
        end
    end
    if share >= d.d * 0.25 then return kind, name end
end
-- Says what was avoidable, if that isn't the last hit itself.
local function Tag(f, d)
    local kind, name = Avoidable(f, d)
    if not kind then return "" end
    return C(GREY, "  avoidable" .. (kind == "raid" and " by the raid" or "") .. (name ~= d.by and ": " .. M(name) or ""))
end
local OTHER = "not on the avoidable list"

local function HowDied(d)
    local by = d.by ~= "" and d.by or "unknown, maybe a fall"
    local top = d.x[1]
    if d.w <= 2 then return M(by), string.format("%s damage within %.1f s, almost no time to react", Short(d.d), d.w) end
    local s = string.format("%s damage in %.0f s, healed for %s", Short(d.d), d.w, Short(d.h))
    if top and top[1] ~= d.by then s = "Mostly " .. M(top[1]) .. ". " .. s end
    return M(by), s
end
local function Parts(d)
    local t = {}
    for _, x in ipairs(d.x) do t[#t + 1] = M(x[1]) .. " " .. Short(x[2]) end
    return table.concat(t, ", ")
end

-- Counts per key, returned as a list with the highest first.
local function Counter()
    local n, list = {}, {}
    return function(key, by)
        if not n[key] then n[key] = { key = key, n = 0 }; list[#list + 1] = n[key] end
        n[key].n = n[key].n + (by or 1)
        return n[key]
    end, function()
        table.sort(list, function(a, b) if a.n ~= b.n then return a.n > b.n end return a.key < b.key end)
        return list
    end
end

local MISS = { team = "the raid failed this", kick = "cast went off, nobody interrupted it" }

local function PullWrong(Line, f)
    local stop = EndOfTry(f)
    -- Avoidable things come first; damage nobody can avoid is less important.
    local first, rest = {}, {}
    for _, d in ipairs(f.deaths) do
        if d.t <= stop then local t = Avoidable(f, d) and first or rest; t[#t + 1] = d end
    end
    local function Deaths(list, max)
        for i = 1, math.min(max, #list) do
            local d = list[i]
            local by, how = HowDied(d)
            Line(LIST, Time(d.t), Who(f, d.p), C(list == first and RED or GREY, by) .. Tag(f, d))
            Line(LIST, "", "", C(GREY, how))
        end
        if #list > max then Line(LIST, "", "", C(GREY, "and " .. #list - max .. " more on the Deaths page")) end
    end
    if #f.deaths == 0 then Line(LIST, C(GREEN, "Nobody died")) end
    if #first > 0 then
        Line(LIST, C(YELLOW, "Avoidable deaths"))
        Deaths(first, 5)
        Line(LIST)
    end
    -- Deadly mistakes first, then those a player repeated most.
    local list, byKey = {}, {}
    for _, m in ipairs(Mistakes(f)) do
        if m.v ~= "maybe" then
            local key = m.p .. m.n
            local g = byKey[key]
            if not g then g = { m = m, n = 0, times = {} }; byKey[key] = g; list[#list + 1] = g end
            g.n = g.n + 1
            g.times[g.n] = Time(m.t)
            g.dead = g.dead or (m.p > 0 and DidKill(f, m))
        end
    end
    table.sort(list, function(a, b)
        local x, y = a.dead and 1 or 0, b.dead and 1 or 0
        if x ~= y then return x > y end
        if a.n ~= b.n then return a.n > b.n end
        return a.m.t < b.m.t
    end)
    Line(LIST, C(YELLOW, "Mechanics done wrong"))
    if #list == 0 then Line(LIST, "", "", C(GREY, "None of the tracked mechanics")) end
    for _, g in ipairs(list) do
        local note = MISS[g.m.v] or (g.dead and C(RED, "part of their death")) or "survived"
        Line(LIST, g.n > 1 and g.n .. "x" or g.times[1], Who(f, g.m.p), M(g.m.n) .. ", " .. note
            .. (g.n > 1 and C(GREY, "  at " .. table.concat(g.times, ", ")) or ""))
    end
    if #rest > 0 then
        Line(LIST)
        Line(LIST, C(GREY, "Less important: deaths to damage that is " .. OTHER))
        Deaths(rest, 3)
    end
    if stop < math.huge then
        Line(LIST)
        Line(LIST, C(GREY, string.format("After %s the pull was lost (%d dead), so later mistakes aren't counted.", Time(stop), WipeAnalyserData.cutoff or 5)))
    end
end

local function NightWrong(Line, fights)
    local kills, wipes, best = 0, 0, nil
    local addKill, killers = Counter()
    local addOther, others = Counter()
    local addFirst, first = Counter()
    local addBad, bad = Counter()
    local addTeam, team = Counter()
    local names, per = {}, {}
    for _, f in ipairs(fights) do
        local name = BossName(f)
        local x = per[name]
        if not x then x = { n = 0, best = 100 }; per[name] = x; names[#names + 1] = name end
        x.n, x.kill, x.best = x.n + 1, x.kill or f.kill, math.min(x.best, f.pct)
        if f.kill then kills = kills + 1 else
            wipes = wipes + 1
            if not best or f.pct < best.pct then best = f end
            for i = 1, math.min(3, #f.deaths) do
                local d = f.deaths[i]
                local by = d.by ~= "" and d.by or "Unknown, maybe a fall"
                if Avoidable(f, d) then addKill(by) else addOther(by) end
                if i == 1 then addFirst(Who(f, d.p)) end
            end
        end
        for _, m in ipairs(Mistakes(f)) do
            if IsOwn(m) then addBad(m.n .. "\n" .. Who(f, m.p)) elseif MISS[m.v] then addTeam(m.n .. "\n" .. MISS[m.v]) end
        end
    end
    local function Section(title, list, max, text)
        Line(LIST, C(YELLOW, title))
        if #list == 0 then Line(LIST, "", C(GREY, "Nothing")) end
        for i = 1, math.min(max, #list) do Line(LIST, list[i].n .. "x", text(list[i].key)) end
        Line(LIST)
    end
    local function Same(key) return key end
    local function Pair(key) local a, b = key:match("^(.-)\n(.*)$"); return b, M(a) end
    local function Raid(key) local a, b = key:match("^(.-)\n(.*)$"); return M(a) .. C(GREY, "  " .. b) end
    Line(LIST, Plural(#fights, "pull") .. ", " .. Plural(kills, "kill") .. ", " .. Plural(wipes, "wipe")
        .. (#names == 1 and best and string.format(". Best wipe: %.0f%% on pull %d%s", best.pct, best.no, state.night == 1 and ", " .. Night(best.night) or "") or ""))
    if #names > 1 then
        for _, name in ipairs(names) do
            local x = per[name]
            Line(LIST, x.n .. "x", name .. "  " .. (x.kill and C(GREEN, "killed") or C(RED, string.format("best %.0f%%", x.best))))
        end
    end
    Line(LIST)
    if wipes > 0 then Section("Avoidable deaths that start the wipes (from the first 3 of each)", killers(), 5, M) end
    Section("Most repeated mistakes", bad(), 8, Pair)
    if #team() > 0 then Section("Failed as a raid", team(), 5, Raid) end
    if wipes > 0 then
        Section("Who dies first", first(), 5, Same)
        Section("Less important: early deaths to damage that is " .. OTHER, others(), 5, M)
    end
end

local function DeathsPage(Line, fights, single)
    if single then
        local f = fights[1]
        if #f.deaths == 0 then Line(LIST, C(GREEN, "Nobody died")) end
        local stop = EndOfTry(f)
        for i, d in ipairs(f.deaths) do
            if d.t > stop and f.deaths[i - 1].t <= stop then Line(LIST, C(GREY, "The pull was already lost here")) end
            local by, how = HowDied(d)
            Line(LIST, Time(d.t), Who(f, d.p), (d.t > stop and C(GREY, by)) or (Avoidable(f, d) and C(RED, by) .. Tag(f, d)) or by .. C(GREY, "  " .. OTHER))
            Line(LIST, "", "", C(GREY, how))
            if #d.x > 1 then Line(LIST, "", "", C(GREY, Parts(d))) end
        end
        return
    end
    local function Group(title, avoidable)
        local add, list = Counter()
        local who = {}
        for _, f in ipairs(fights) do
            local stop = EndOfTry(f)
            for _, d in ipairs(f.deaths) do
                if d.t <= stop and (Avoidable(f, d) ~= nil) == avoidable then
                    local by = d.by ~= "" and d.by or "Unknown, maybe a fall"
                    add(by)
                    who[by] = who[by] or { Counter() }
                    who[by][1](Who(f, d.p))
                end
            end
        end
        Line(LIST, title)
        if #list() == 0 then Line(LIST, "None") end
        for _, k in ipairs(list()) do
            Line(LIST, k.n .. "x", "", M(k.key))
            local t, names = {}, who[k.key][2]()
            for i = 1, math.min(5, #names) do t[i] = names[i].key .. " " .. names[i].n end
            Line(LIST, "", "", table.concat(t, C(GREY, ", ")) .. (#names > 5 and C(GREY, " and " .. #names - 5 .. " more") or ""))
        end
    end
    Group(C(YELLOW, "Avoidable deaths, by what gave the last hit"), true)
    Line(LIST)
    Group(C(GREY, "Less important: deaths to damage that is " .. OTHER), false)
end

local function MistakesPage(Line, fights, single)
    if single then
        local f = fights[1]
        for _, m in ipairs(Mistakes(f)) do
            local note = MISS[m.v] or (m.v == "maybe" and C(YELLOW, "maybe a mistake")) or (DidKill(f, m) and C(RED, "part of their death")) or "survived"
            Line(LIST, Time(m.t), Who(f, m.p), M(m.n) .. ", " .. note .. (m.a > 0 and m.p > 0 and C(GREY, "  " .. Short(m.a) .. " damage" .. (m.k > 1 and " in " .. m.k .. " hits" or "")) or ""))
        end
    else
        local add, list = Counter()
        local kind, who = {}, {}
        for _, f in ipairs(fights) do
            for _, m in ipairs(Mistakes(f)) do
                add(m.n)
                kind[m.n] = m.v
                who[m.n] = who[m.n] or { Counter() }
                if m.p > 0 then who[m.n][1](Who(f, m.p)) end
            end
        end
        local order = list()
        local rank = { avoid = 1, team = 2, kick = 2, maybe = 3 }
        table.sort(order, function(a, b)
            local x, y = rank[kind[a.key]], rank[kind[b.key]]
            if x ~= y then return x < y end
            if a.n ~= b.n then return a.n > b.n end
            return a.key < b.key
        end)
        for _, k in ipairs(order) do
            local v = kind[k.key]
            Line(LIST, k.n .. "x", "", M(k.key) .. (MISS[v] and C(GREY, "  " .. MISS[v]) or v == "maybe" and C(YELLOW, "  maybe a mistake") or ""))
            local t, names = {}, who[k.key][2]()
            for i = 1, math.min(5, #names) do t[i] = names[i].key .. " " .. names[i].n end
            if #t > 0 then Line(LIST, "", "", table.concat(t, C(GREY, ", ")) .. (#names > 5 and C(GREY, " and " .. #names - 5 .. " more") or "")) end
        end
    end
    local id = single and fights[1].id or Bosses()[state.boss].id
    if not id then
        Line(LIST)
        Line(LIST, C(GREY, "Choose one boss to see which mechanics it checks there."))
        return
    end
    -- Says openly what is judged and what never showed up in the logs.
    local on, off = {}, {}
    for _, m in ipairs(WipeAnalyserData.seen[id] or {}) do
        local t = m[3] and on or off
        t[#t + 1] = m[1]
    end
    Line(LIST)
    Line(LIST, C(YELLOW, "Mechanics it checks on this boss"))
    if #on + #off == 0 then Line(LIST, C(GREY, "None yet, so only deaths are shown")) end
    for _, n in ipairs(on) do Line(LIST, M(n)) end
    for _, n in ipairs(off) do Line(LIST, C(GREY, n .. " (not in these logs)")) end
end

local function PlayersPage(Line, fights)
    local all, list = {}, {}
    for _, f in ipairs(fights) do
        for i, p in ipairs(f.who) do
            local x = all[p[1]]
            if not x then x = { name = Who(f, i), sort = p[1], pulls = 0, deaths = 0, own = 0, first = 0, bad = 0 }; all[p[1]] = x; list[#list + 1] = x end
            x.pulls = x.pulls + 1
        end
        local stop = EndOfTry(f)
        for i, d in ipairs(f.deaths) do
            local x = all[f.who[d.p][1]]
            if d.t <= stop then
                x.deaths = x.deaths + 1
                if Avoidable(f, d) == "own" then x.own = x.own + 1 end
            end
            if i == 1 then x.first = x.first + 1 end
        end
        for _, m in ipairs(Mistakes(f)) do if IsOwn(m) then local x = all[f.who[m.p][1]]; x.bad = x.bad + 1 end end
    end
    -- Per pull, so nobody looks worse just for being there every night.
    table.sort(list, function(a, b)
        local x, y = (a.bad + a.own) / a.pulls, (b.bad + b.own) / b.pulls
        if x ~= y then return x > y end
        x, y = a.deaths / a.pulls, b.deaths / b.pulls
        if x ~= y then return x > y end
        return a.sort < b.sort
    end)
    Line(PLAYERS, C(YELLOW, "Player"), C(YELLOW, "Mistakes"), C(YELLOW, "Avoidable deaths"), C(YELLOW, "All deaths"), C(YELLOW, "Died first"), C(YELLOW, "Pulls"))
    for _, x in ipairs(list) do
        local function N(n) return n == 0 and C(GREY, "0") or tostring(n) end
        Line(PLAYERS, x.name, N(x.bad), N(x.own), N(x.deaths), N(x.first), tostring(x.pulls))
    end
end

local function PullsPage(Line, pulls)
    Line(TABLE, C(YELLOW, "Pull"), C(YELLOW, "Result"), C(YELLOW, "Length"), C(YELLOW, "Mistakes"), C(YELLOW, "First death"))
    local last
    for i = 2, #pulls do
        local f, n = pulls[i], 0
        for _, m in ipairs(Mistakes(f)) do if m.v ~= "maybe" then n = n + 1 end end
        local d = f.deaths[1]
        if state.boss == 1 or state.night == 1 then
            local title = (state.night == 1 and Night(f.night) or "") .. (state.boss == 1 and (state.night == 1 and ", " or "") .. BossName(f) or "")
            if title ~= last then Line(TABLE, C(YELLOW, title)) end
            last = title
        end
        Line(TABLE, string.format("%d  %s", f.no, C(GREY, f.at)), Result(f), Time(f.dur), tostring(n),
            d and Who(f, d.p) .. " " .. Time(d.t) or C(GREY, "none")).click = function() state.pull = i; state.tab = "wrong"; Refresh() end
    end
end

local function BuildLines()
    local lines, pulls = {}, Pulls()
    local function Line(cols, ...)
        local l = { cols = cols, ... }
        lines[#lines + 1] = l
        return l
    end
    if #pulls < 2 then
        Line(LIST, WipeAnalyserData and "No pulls here." or "No logs yet. Click Get new logs below.")
        return lines
    end
    local single = state.pull > 1
    local fights = {}
    if single then fights[1] = pulls[state.pull] else for i = 2, #pulls do fights[i - 1] = pulls[i] end end
    if state.tab == "wrong" then
        if single then PullWrong(Line, fights[1]) else NightWrong(Line, fights) end
    elseif state.tab == "deaths" then DeathsPage(Line, fights, single)
    elseif state.tab == "mistakes" then MistakesPage(Line, fights, single)
    elseif state.tab == "players" then PlayersPage(Line, fights)
    else PullsPage(Line, pulls) end
    return lines
end

-- Several spells can share a name. The first one that the game describes is shown.
local function SpellOf(name)
    local ids = WipeAnalyserData.spells[name]
    for _, id in ipairs(ids) do
        local text = C_Spell.GetSpellDescription(id)
        if text and text ~= "" then return id, true end
    end
    return ids[1]
end
local tipName
local function ShowTip(row, link)
    tipName = link:match("^addon:WipeAnalyser:(.+)$")
    if not tipName then return end
    local id, described = SpellOf(tipName)
    GameTooltip:SetOwner(row, "ANCHOR_CURSOR")
    GameTooltip:SetSpellByID(id)
    if not described then GameTooltip:AddLine("The game has no description for this one.", 0.6, 0.6, 0.6, true) end
    GameTooltip:Show()
end
local function HideTip() tipName = nil; GameTooltip:Hide() end

local function GetRow(i)
    if rows[i] then return rows[i] end
    local r = CreateFrame("Button", nil, frame.content)
    r:SetSize(WIDTH, ROW)
    r:SetPoint("TOPLEFT", 0, -(i - 1) * ROW)
    r.stripe = r:CreateTexture(nil, "BACKGROUND")
    r.stripe:SetAllPoints()
    r.stripe:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.04 or 0)
    r.hover = r:CreateTexture(nil, "HIGHLIGHT")
    r.hover:SetAllPoints()
    r.hover:SetColorTexture(1, 1, 1, 0.12)
    r.cells = {}
    for c = 1, 6 do
        local t = r:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        t:SetJustifyH("LEFT")
        t:SetWordWrap(false)
        r.cells[c] = t
    end
    r:SetHyperlinksEnabled(true)
    r:SetScript("OnHyperlinkEnter", ShowTip)
    r:SetScript("OnHyperlinkLeave", HideTip)
    rows[i] = r
    return r
end

function Refresh()
    if tipName then HideTip() end
    local lines = BuildLines()
    for i, l in ipairs(lines) do
        local r = GetRow(i)
        for c, cell in ipairs(r.cells) do
            local text = l[c]
            if text and text ~= "" then
                -- A cell may use the space of empty cells to its right.
                local stop = WIDTH
                for n = c + 1, #l.cols do if l[n] and l[n] ~= "" then stop = l.cols[n] - 6 break end end
                cell:ClearAllPoints()
                cell:SetPoint("LEFT", l.cols[c] + 4, 0)
                cell:SetWidth(stop - l.cols[c] - 4)
                cell:SetText(text)
                cell:Show()
            else
                cell:Hide()
            end
        end
        r:SetScript("OnClick", l.click)
        local link = false
        for c = 1, #l.cols do link = link or (l[c] or ""):find("|Haddon:", 1, true) ~= nil end
        r:EnableMouse(l.click ~= nil or link)
        r.hover:SetAlpha(l.click and 1 or 0)
        r:Show()
    end
    for i = #lines + 1, #rows do rows[i]:Hide() end
    frame.content:SetHeight(math.max(1, #lines * ROW))
    frame.scroll:SetVerticalScroll(0)
    for key, b in pairs(frame.tabs) do b:SetSelected(key == state.tab) end
    for _, menu in ipairs(frame.menus) do menu:GenerateMenu() end -- updates the shown choice
    local f = state.pull > 1 and Pulls()[state.pull]
    local t = ""
    if f then
        t = string.format("%s, pull %d on %s: %s after %s%s", BossName(f), f.no, Night(f.night), Result(f), Time(f.dur), f.phase and " in " .. f.phase or "")
    elseif WipeAnalyserData then
        t = "Choose one pull at the top right to see what happened in it."
    end
    frame.summary:SetText(t .. (WipeAnalyserData and C(GREY, "   Updated " .. WipeAnalyserData.generated) or ""))
end

-- UI addons often restyle buttons as black on black, so these draw their own background.
local function MakeButton(text, width, onClick)
    local b = CreateFrame("Button", nil, frame)
    b:SetSize(width, 24)
    local edge = b:CreateTexture(nil, "BACKGROUND")
    edge:SetAllPoints()
    edge:SetColorTexture(0.62, 0.28, 0.24, 1)
    b.fill = b:CreateTexture(nil, "BORDER")
    b.fill:SetPoint("TOPLEFT", 1, -1)
    b.fill:SetPoint("BOTTOMRIGHT", -1, 1)
    b.label = b:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    b.label:SetPoint("CENTER")
    b.label:SetText(text)
    local hover = b:CreateTexture(nil, "HIGHLIGHT")
    hover:SetAllPoints()
    hover:SetColorTexture(1, 1, 1, 0.12)
    function b:SetSelected(on)
        if on then self.fill:SetColorTexture(0.52, 0.16, 0.14, 1) else self.fill:SetColorTexture(0.20, 0.12, 0.12, 1) end
    end
    b:SetSelected(false)
    b:SetScript("OnClick", onClick)
    return b
end

-- A labelled dropdown. items() returns the current list, label(item) its text.
local function Dropdown(title, x, width, field, items, label, after)
    local cap = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    cap:SetPoint("TOPLEFT", x + 2, -32)
    cap:SetText(title)
    local d = CreateFrame("DropdownButton", nil, frame, "WowStyle1DropdownTemplate")
    d:SetWidth(width)
    d:SetPoint("TOPLEFT", x, -46)
    d:SetDefaultText("No data")
    d:SetupMenu(function(_, root)
        root:SetScrollMode(400)
        for i, item in ipairs(items()) do
            root:CreateRadio(label(item), function(n) return state[field] == n end, function(n)
                state[field] = n
                if after then after() end
                Refresh()
            end, i)
        end
    end)
    frame.menus[#frame.menus + 1] = d
end

-- Addons can't start programs, so this hands over the updater's path to paste into Windows' Run box.
local function BuildUpdatePanel()
    local p = CreateFrame("Frame", nil, frame)
    p:SetPoint("TOPLEFT", 12, -132)
    p:SetPoint("BOTTOMRIGHT", -12, 46)
    p:SetFrameLevel(frame:GetFrameLevel() + 50)
    p:EnableMouse(true)
    local bg = p:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0.06, 0.05, 0.08, 1)
    p.text = p:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    p.text:SetPoint("TOPLEFT", 16, -20)
    p.text:SetWidth(650)
    p.text:SetJustifyH("LEFT")
    p.text:SetSpacing(6)
    local box = CreateFrame("EditBox", nil, p, "InputBoxTemplate")
    box:SetSize(644, 24)
    box:SetPoint("TOPLEFT", 22, -110)
    box:SetAutoFocus(false)
    box:SetScript("OnEscapePressed", function() p:Hide() end)
    box:SetScript("OnTextChanged", function(self, user)
        if user then self:SetText(p.path or ""); self:HighlightText() end -- keep the path intact
    end)
    p.box = box
    p:SetScript("OnShow", function()
        local data = WipeAnalyserData
        p.path = data and data.updater and ('"' .. data.updater .. '"')
        if p.path then
            p.text:SetText("1. Press Ctrl+C to copy the line below.\n2. Press Windows+R, then Ctrl+V and Enter. The updater opens."
                .. "\n3. When it says Ready or Done, click Load new logs here.")
            box:Show()
            box:SetText(p.path)
            box:SetFocus()
            box:HighlightText()
        else
            p.text:SetText("Run Update.bat once from this folder in your WoW installation:"
                .. "\n_retail_\\Interface\\AddOns\\WipeAnalyser\\Updater\n\nAfter that, this page gives you a shortcut to copy.")
            box:Hide()
        end
    end)
    p:Hide()
    return p
end

-- A new night keeps the chosen boss, if it was pulled that night.
local function PickNight()
    local boss
    for i, b in ipairs(Bosses()) do if b.name == state.bossName then boss = i end end
    state.boss, state.pull = boss or 1, 1
end
local function PickBoss() state.bossName = Bosses()[state.boss].name; state.pull = 1 end

local function Build()
    frame = CreateFrame("Frame", "WipeAnalyserFrame", UIParent, "BasicFrameTemplateWithInset")
    frame:SetSize(760, 580)
    frame:SetPoint("CENTER")
    frame:SetFrameStrata("HIGH")
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    tinsert(UISpecialFrames, "WipeAnalyserFrame") -- Escape closes it
    local title = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    title:SetPoint("TOP", 0, -5)
    title:SetText("Wipe Analyser")

    -- Solid backdrop, because some UI addons make window templates see-through.
    local bg = frame:CreateTexture(nil, "BACKGROUND", nil, 7)
    bg:SetPoint("TOPLEFT", 2, -2)
    bg:SetPoint("BOTTOMRIGHT", -2, 2)
    bg:SetColorTexture(0.07, 0.05, 0.05, 0.97)

    frame.menus = {}
    Dropdown("Raid night", 16, 160, "night", Nights, function(n) return n.label or Night(n.night) end, PickNight)
    Dropdown("Boss", 184, 260, "boss", Bosses, function(b) return b.name end, PickBoss)
    Dropdown("Pull", 452, 290, "pull", Pulls, function(f)
        if f == "all" then return "All pulls" end
        return string.format("%d  %s  %s", f.no, Result(f), Time(f.dur)) .. (state.boss == 1 and "  " .. f.name or "") .. (state.night == 1 and "  " .. f.night:sub(6) or "")
    end)

    frame.summary = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    frame.summary:SetPoint("TOPLEFT", 18, -80)
    frame.summary:SetWidth(724)
    frame.summary:SetJustifyH("LEFT")

    frame.tabs = {}
    local step = 732 / #TABS
    for i, t in ipairs(TABS) do
        local b = MakeButton(t[2], step - 6, function() state.tab = t[1]; frame.update:Hide(); Refresh() end)
        b:SetPoint("TOPLEFT", 16 + (i - 1) * step, -102)
        frame.tabs[t[1]] = b
    end

    frame.scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
    frame.scroll:SetPoint("TOPLEFT", 16, -134)
    frame.scroll:SetPoint("BOTTOMRIGHT", -34, 46)
    frame.content = CreateFrame("Frame", nil, frame.scroll)
    frame.content:SetSize(WIDTH, 1)
    frame.scroll:SetScrollChild(frame.content)

    frame.update = BuildUpdatePanel()
    local get = MakeButton("Get new logs", 164, function() frame.update:SetShown(not frame.update:IsShown()) end)
    get:SetPoint("BOTTOMLEFT", 16, 14)
    MakeButton("Load new logs", 164, function() ReloadUI() end):SetPoint("LEFT", get, "RIGHT", 8, 0)
    frame:Hide()
end

function WipeAnalyser_Toggle()
    if not frame then
        -- Descriptions load in the background, so they are ready when the mouse gets there.
        for _, ids in pairs(WipeAnalyserData and WipeAnalyserData.spells or {}) do
            for _, id in ipairs(ids) do C_Spell.RequestLoadSpellData(id) end
        end
        Build()
        state.night = #Nights() > 1 and 2 or 1 -- opens on the newest night
    end
    if frame:IsShown() then frame:Hide() else frame:Show(); Refresh() end
end

SLASH_WIPEANALYSER1 = "/wipes"
SLASH_WIPEANALYSER2 = "/wipeanalyser"
SlashCmdList.WIPEANALYSER = WipeAnalyser_Toggle
