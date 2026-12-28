-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Modules for the home screen of the plugin SimpleUI: today's most interesting line of
the profile, the book that is being read, the week, and today's reading. Each is a
headline and a sentence, and a tap opens the page behind it.

    simpleui.register(plugin)    plugin: ours. Call it whenever KOReader makes it

The contract is SimpleUI's, "ADDING AN EXTERNAL MODULE" in its
modules/sui_moduleregistry.lua. The reader adds a module in SimpleUI's own menu;
until then it is off. Without SimpleUI, or if its contract has changed, nothing
happens. Fonts, sizes and colours are SimpleUI's, so that it looks like its neighbours.
]]

local GestureRange = require("ui/gesturerange")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local logger = require("logger")
local _ = require("readingprofile_l10n")
local api = require("readingprofile_api")
local phrases = require("readingprofile_phrases")

local ID = "readingprofile"
local HEADLINE_LINES, SENTENCE_LINES = 2, 3
local ELEMENTS = { "headline", "sentence" }

local simpleui = {}

-- SimpleUI's registry that has our module. After an update of SimpleUI it is another.
local registry
-- Our plugin, if neither the book nor the file browser has it.
local plugin
-- By module id, what it says: { day, big, say, score }. It stays while something new is
-- worked out, but only on its day.
local shown = {}
-- By module id, what was drawn last: { words, now() }. now() gives the words it would get now.
local drawn = {}

local function report(err)
    logger.warn("ReadingProfile: problem in", "SimpleUI", tostring(err):match("[%w_]+%.lua:%d+") or "")
end

local function say(key, values)
    return phrases.text(key, values, _.env()) or key
end

-- What it says ---------------------------------------------------------------------------

local function is_same(a, b) return a.big == b.big and a.say == b.say and a.week == b.week end

-- The home screen again. If it isn't in front, it asks us when it comes back.
local function refresh_home()
    local home = package.loaded["screens/sui_homescreen"]
    if type(home) ~= "table" or type(home.refreshNow) ~= "function" then return end
    local ok, err = pcall(home.refreshNow)
    if not ok then report(err) end
end

-- Only for other words: on e-ink every redraw is seen.
local function refresh_if_new()
    for _id, last in pairs(drawn) do
        if not is_same(last.words, last.now()) then
            -- What is still there comes back in when it is drawn; a module that was taken out doesn't.
            drawn = {}
            return refresh_home()
        end
    end
end

-- What each module says of the facts: { big, say, score|nil }, or nil if there is nothing yet.
-- learning: what stands there until then.
local MODULES = {
    { id = ID, name = "menu.title", learning = { "home.learning", "home.learning_s" }, has_week = true,
        event = "onShowReadingProfile",
        words = function(facts)
            return facts.line and { big = facts.line.big, say = facts.line.say, score = facts.week and facts.week.score }
        end },
    { id = ID .. "_book", name = "home.book", label = "home.book_label", learning = { "home.no_book", "home.no_book_s" },
        event = "onShowReadingBook",
        words = function(facts)
            local book = facts.last_book
            return book and { big = book.big, say = book.is_guess and book.say .. " " .. say("home.guess") or book.say }
        end },
    { id = ID .. "_week", name = "home.your_week", label = "label.week", learning = { "home.learning", "home.learning_s" },
        event = "onShowReadingProfile",
        words = function(facts)
            if facts.week then return { big = facts.week.big, say = facts.week.say } end
            -- In the first weeks there is no number yet.
            local read_s = (facts.last_7_days_s or 0) + (facts.today_s or 0)
            return read_s >= 60 and { big = say("sofar.big", { read_s = read_s }), say = say("home.eight") } or nil
        end },
    { id = ID .. "_today", name = "home.day", label = "details.today", learning = { "home.learning", "home.learning_s" },
        event = "onShowReadingSittings",
        words = function(facts)
            if not facts.today_s then return nil end
            return { big = facts.today_s >= 60 and say("home.today", { read_s = facts.today_s }) or say("home.today_none"),
                say = facts.last_7_days_s >= 60 and say("home.seven", { read_s = facts.last_7_days_s }) or nil }
        end },
}

local function current(kind)
    local day, last = os.date("%Y-%m-%d"), shown[kind.id]
    local facts = api.facts(refresh_if_new)
    local words = facts and facts.is_recording and (kind.words(facts)
        or { big = say(kind.learning[1]), say = say(kind.learning[2]) })
    if words then
        words.day = day
        shown[kind.id] = words
    elseif facts or not last or last.day ~= day then
        shown[kind.id] = { day = day, big = say("home.open"), say = say("home.open_s"), is_invitation = true }
    end
    return shown[kind.id]
end

-- Something was deleted: what is shown may name it. It goes at once, the new words follow.
api.on_clear = function()
    shown = {}
    refresh_if_new()
end

local function open_page(event)
    for _i, name in ipairs({ "apps/reader/readerui", "apps/filemanager/filemanager" }) do
        local class = package.loaded[name]
        local ours = class and class.instance and class.instance.readingprofile
        if ours then
            ours[event](ours)
            return true
        end
    end
    if plugin then plugin[event](plugin) end
    return true
end

-- The module ----------------------------------------------------------------------------

local function make_module(kind)
    local ID = kind.id
    local Config = require("infra/sui_config")
    local UI = require("infra/sui_core")
    local Settings = require("infra/sui_store")
    local Style = require("features/sui_style")
    local Chrome = require("features/sui_module_chrome")

    local M = { id = ID, name = say(kind.name), label = say(kind.label or kind.name), category = "stats",
        enabled_key = ID .. "_enabled", default_on = false, text_elems = ELEMENTS }

    if Config.declareTextVariants then Config.declareTextVariants(ID, { headline = "bold" }) end
    if Config.declareTextColors then Config.declareTextColors(ID, ELEMENTS, {}) end

    local function week_key(pfx) return (pfx or "") .. ID .. "_week" end
    local function align_key(pfx) return (pfx or "") .. ID .. "_align" end

    local function has_week(pfx) return kind.has_week and Settings:readSetting(week_key(pfx)) == true end

    local function open()
        local last = shown[ID]
        return open_page(last and last.is_invitation and "onShowReadingProfile" or kind.event)
    end

    -- What stands there, to see whether it has to be drawn again.
    local function words_of(ctx)
        local now = current(kind)
        local week = has_week(ctx.pfx) and now.score and say("home.week", { score = now.score }) or nil
        return { big = now.big, say = now.say, week = week }
    end

    local function has_drawn(words, pfx)
        drawn[ID] = { words = words, now = function() return words_of({ pfx = pfx }) end }
    end

    local function body(words, w, ctx)
        local scale = Config.getModuleScale(ID, ctx.pfx) * (ctx.landscape_factor or 1)
        local styles = Config.resolveTextStyles(ctx, ID, ELEMENTS)
        local ink = ctx.ink or Chrome.PLAIN_INK
        local align = Config.getAlignment(align_key(ctx.pfx))
        local function text(string_, element, size, color, lines)
            local face, bold = Style.getTextFace(styles[element],
                math.max(7, math.floor(size * scale * styles[element].scale)))
            local options = { text = string_, face = face, bold = bold, width = w, alignment = align,
                fgcolor = Style.textColor(styles[element], ctx.palette, color) }
            local box = UI.makeTextBox(options, ctx.text_alpha)
            local inner = box._inner or box
            local most = inner.line_height_px and inner.line_height_px * lines
            if most and inner:getSize().h > most then
                box:free()
                options.height, options.height_adjust, options.height_overflow_show_ellipsis = most, true, true
                box = UI.makeTextBox(options, ctx.text_alpha)
            end
            return box
        end
        local gap = math.max(1, math.floor(UI.PAD2 / 2 * scale))
        local group = VerticalGroup:new{ align = "center", VerticalSpan:new{ width = UI.PAD2 },
            text(words.big, "headline", Style.FS_TITLE, ink.blk, HEADLINE_LINES) }
        local function add(widget)
            group[#group + 1] = VerticalSpan:new{ width = gap }
            group[#group + 1] = widget
        end
        if words.say then add(text(words.say, "sentence", Style.FS_DETAIL, ink.sub, SENTENCE_LINES)) end
        if words.week then add(text(words.week, "sentence", Style.FS_DETAIL, ink.sub, 1)) end
        group[#group + 1] = VerticalSpan:new{ width = UI.PAD2 }
        return group
    end

    local function put_stop(content, ctx)
        if ctx.kbStops then ctx.kbStops(ID, { { id = ID, widget = content } }) end
    end

    function M.build(w, ctx)
        local words = words_of(ctx)
        local content = InputContainer:new{ rp_w = w, rp_words = words, body(words, w, ctx) }
        local size = content[1]:getSize()
        content.dimen = Geom:new{ x = 0, y = 0, w = size.w, h = size.h }
        content.ges_events = { TapProfile = { GestureRange:new{ ges = "tap",
            range = function() return content.dimen end } } }
        content.onTapProfile = open
        if ctx.kbStops then UI.makeFocusable(content, open) end
        put_stop(content, ctx)
        has_drawn(words, ctx.pfx)
        return content
    end

    -- True if it says something else now, "rebuild" if that needs another height.
    local function update(content, ctx)
        local words, old = words_of(ctx), content.rp_words
        if is_same(words, old) then return false end
        local new = body(words, content.rp_w, ctx)
        if new:getSize().h ~= content[1]:getSize().h then
            new:free()
            return "rebuild"
        end
        content[1]:free()
        content[1], content.rp_words = new, words
        has_drawn(words, ctx.pfx)
        put_stop(content, ctx)
        return true
    end

    M.onResume = update

    -- After a wake: it may be another day.
    function M.updateStats(content, ctx)
        local result = update(content, ctx)
        if result ~= "rebuild" then return result end
        UIManager:nextTick(refresh_home)
        return false
    end

    -- An estimate, as in SimpleUI's own modules: one line and two under it.
    function M.getHeight(ctx)
        local scale = Config.getModuleScale(ID, ctx and ctx.pfx) * (ctx and ctx.landscape_factor or 1)
        local styles = Config.resolveTextStyles(ctx, ID, ELEMENTS)
        local function line_h(element, size)
            return Style.faceHeight((Style.getTextFace(styles[element],
                math.max(7, math.floor(size * scale * styles[element].scale)))))
        end
        return 2 * UI.PAD2 + math.floor(UI.PAD2 / 2 * scale) + line_h("headline", Style.FS_TITLE)
            + 2 * line_h("sentence", Style.FS_DETAIL)
    end

    function M.getMenuItems(menu)
        local pfx, refresh, translate = menu.pfx, menu.refresh, menu._ or _
        return Config.buildModuleMenu({
            content = kind.has_week and { {
                text = say("home.show_week"),
                checked_func = function() return has_week(pfx) end,
                keep_menu_open = true,
                callback = function()
                    Settings:saveSetting(week_key(pfx), not has_week(pfx))
                    refresh()
                end,
            } } or nil,
            appearance = {
                size = { Config.makeScaleItem({
                    text_func = function() return translate("Scale") end,
                    enabled_func = function() return not Config.isScaleLinked() end,
                    title = translate("Scale"),
                    info = translate("Scale for this module.\n100% is the default size."),
                    get = function() return Config.getModuleScalePct(ID, pfx) end,
                    set = function(value) Config.setModuleScale(value, ID, pfx) end,
                    refresh = refresh,
                }) },
                text = { mod_id = ID, elems = ELEMENTS,
                    labels = { headline = say("home.headline"), sentence = say("home.sentence") },
                    info = translate("Size of this text.\n100% is the default size."),
                    pfx = pfx, refresh = refresh, _lc = translate },
                extra = { Config.makeAlignmentItem{ key = align_key(pfx), refresh = refresh, _lc = translate } },
            },
        }, menu)
    end

    -- Drawing the home screen must never fail because of us.
    for name, on_error in pairs({ build = false, onResume = false, updateStats = false, getHeight = 0,
        getMenuItems = false }) do
        local fn = M[name]
        M[name] = function(...)
            local ok, result = pcall(fn, ...)
            if ok then return result end
            report(result)
            return on_error or nil
        end
    end
    return M
end

function simpleui.register(ours)
    plugin = ours or plugin
    -- All plugins are loaded before the first one is made, so SimpleUI is there by
    -- now, whichever of us comes first.
    local ok, theirs = pcall(require, "modules/moduleregistry")
    if not ok or type(theirs) ~= "table" or type(theirs.register) ~= "function" or theirs == registry then return end
    local err
    ok, err = pcall(function()
        -- All of them, or none if SimpleUI has changed.
        local made = {}
        for i, kind in ipairs(MODULES) do made[i] = make_module(kind) end
        for _i, module in ipairs(made) do theirs.register(module) end
    end)
    if ok then registry = theirs else report(err) end
end

return simpleui
