-- quwi — Quota Widget bar widget for Noctalia.
--
-- Data comes from the shared core helper installed at
-- ~/.local/share/quwi/fetch_quota.py, which
-- also owns the state file read below. update() only re-reads
-- cached state (no network); onClick runs one manual ping;
-- onRightClick imports the API key from the clipboard via
-- the helper's --store-clipboard mode (wl-paste/xclip),
-- then refreshes once.

local HELPER = noctalia.expandPath("~/.local/share/quwi/fetch_quota.py")
local STATE_PATH = noctalia.expandPath("~/.local/state/quwi/state.json")

local state = nil
local loading = false

local function isNum(v)
    return type(v) == "number"
end

local function isTable(v)
    return type(v) == "table"
end

local function fmtMoney(v, digits)
    if not isNum(v) or v < 0 then
        return "--"
    end
    return "$" .. string.format("%." .. tostring(digits or 2) .. "f", v)
end

local function fractionOf(s)
    if s == nil then
        return -1
    end
    local lim = isNum(s.l) and s.l > 0 and s.l or (isNum(state and state.quota_usd) and state.quota_usd or 0)
    if not isNum(s.r) or lim <= 0 then
        return -1
    end
    local f = s.r / lim
    if f < 0 then
        return 0
    end
    if f > 1 then
        return 1
    end
    return f
end

local function sparkline()
    local levels = { " ", "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }
    local out = {}
    for _, s in ipairs(state and state.samples or {}) do
        local f = fractionOf(s)
        if f >= 0 then
            out[#out + 1] = levels[math.floor(f * (#levels - 1) + 0.5) + 1]
        end
    end
    return table.concat(out)
end

local function render()
    if state == nil then
        barWidget.setText("$--")
        barWidget.setTooltip({
            { key = "quwi quota", value = "no cached data yet" },
            { key = "Hint", value = "click the widget to refresh" },
        })
        return
    end
    local label = "quwi"
    if isTable(state.providers) and isTable(state.providers[state.primary or ""]) then
        local l = state.providers[state.primary].label
        if type(l) == "string" and l ~= "" then
            label = l
        end
    end
    local remaining = state.remaining_usd
    local frac = fractionOf({ r = remaining, l = state.quota_usd })
    barWidget.setText(fmtMoney(remaining, 2))
    local rows = {
        { key = label, value = fmtMoney(remaining, 4) },
        { key = "Percent left", value = frac >= 0 and string.format("%.2f%%", frac * 100) or "--" },
        { key = "Limit", value = fmtMoney(state.quota_usd, 2) },
        { key = "Spent", value = fmtMoney(state.spent_usd, 4) },
        { key = "Scope / window", tostring(state.scope or "?") .. " / " .. tostring(state.window or "?") },
        { key = "Resets at", tostring(state.reset_at or "--") },
        { key = "Probe ping cost", isNum(state.cost_usd) and state.cost_usd >= 0 and ("$" .. string.format("%.6f", state.cost_usd)) or "--" },
        { key = "Probe ping tokens", isNum(state.total_tokens) and state.total_tokens >= 0 and string.format("%.0f", state.total_tokens) or "--" },
        { key = "Checked", tostring(state.fetched_at or "--") },
    }
    local spark = sparkline()
    if spark ~= "" then
        rows[#rows + 1] = { key = "History", value = spark }
    end
    barWidget.setTooltip(rows)
    if frac >= 0 and frac < 0.20 then
        barWidget.setColor("#d64541")
    elseif frac >= 0 and frac < 0.50 then
        barWidget.setColor("#d99a26")
    else
        barWidget.setColor("on_surface", "script")
    end
end

local function loadCached()
    local raw = noctalia.readFile(STATE_PATH)
    if raw ~= nil then
        local decoded = noctalia.json.decode(raw)
        if decoded ~= nil then
            state = decoded
        end
    end
    render()
end

local function runHelper(args, cb)
    local argv = { "python3", HELPER }
    for _, a in ipairs(args) do
        argv[#argv + 1] = a
    end
    return noctalia.runAsync(argv, cb)
end

local function refresh()
    if loading then
        return
    end
    loading = true
    runHelper({}, function(result)
        loading = false
        if result.exitCode ~= 0 then
            local msg = result.stderr ~= "" and result.stderr or "Quota fetch failed"
            noctalia.notifyError("quwi", msg)
            return
        end
        local decoded = noctalia.json.decode(result.stdout or "")
        if decoded ~= nil then
            state = decoded
            render()
        end
    end)
end

local function importKey()
    if loading then
        return
    end
    loading = true
    runHelper({ "--store-clipboard", "--provider", (state and state.primary) or "freeinference" }, function(result)
        loading = false
        if result.exitCode == 0 then
            refresh()
        else
            noctalia.notifyError("quwi", "Key import failed")
        end
    end)
end

function update()
    loadCached()
end

function onClick()
    refresh()
end

function onRightClick()
    importKey()
end

noctalia.setUpdateInterval(60000)
loadCached()
