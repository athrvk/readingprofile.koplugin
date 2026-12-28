-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Modules for the home screen of the plugin SimpleUI: the book to go on with, the last
seven days as a picture, and one discovery a day. A tap opens the book, or the page
behind it.

    simpleui.register(plugin)    plugin: ours. Call it whenever KOReader makes it

The contract is SimpleUI's, "ADDING AN EXTERNAL MODULE" in its
modules/sui_moduleregistry.lua. The reader adds a module in SimpleUI's own menu;
until then it is off. Without SimpleUI, or if its contract has changed, nothing
happens. Fonts, sizes and colours are SimpleUI's, so that it looks like its neighbours.
]]

local GestureRange = require("ui/gesturerange")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local TextWidget = require("ui/widget/textwidget")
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
-- A full bar of the week is the longest day, but never less than this.
local FULL_S = 1800

local simpleui = {}

-- SimpleUI's registry that has our module. After an update of SimpleUI it is another.
local registry
-- Our plugin, if neither the book nor the file browser has it.
local plugin
-- By module id, what it says: { day, top, big, say, days }, or { day, is_empty }: it takes no
-- place. It stays while something new is worked out, but only on its day.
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

-- What can be seen of it, as one text.
local function look(words)
    if words.is_empty then return "" end
    local parts = { words.top or "", words.big, words.say or "" }
    for _i, day in ipairs(words.days or {}) do
        parts[#parts + 1] = day.day
        for _j, read_s in ipairs(day) do parts[#parts + 1] = "+" .. math.floor(read_s / 60) end
    end
    return table.concat(parts, "\n")
end

local function is_same(a, b) return look(a) == look(b) end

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

local function sentences(...)
    local list = {}
    for i = 1, select("#", ...) do list[#list + 1] = (select(i, ...)) end
    return #list > 0 and table.concat(list, " ") or nil
end

local function continue_words(facts)
    local chapter, book = facts.last_chapter, facts.last_book
    if not chapter and not book then return nil end
    local values = book and { left_s = book.left_s, day = book.around_day, weekend = book.weekend,
        soon = book.around_day and book.around_day <= facts.days[#facts.days].day + 1 } or {}
    local guess = book and book.is_guess and say("home.guess") or nil
    if not chapter then
        return { top = book.title, big = say("open.left", values),
            say = sentences(book.around_day and say("home.finish", values) or guess, book.around_day and guess or nil) }
    end
    local fits = chapter.fits_before
        and say("home.fits", { at = math.floor(chapter.fits_before / 5 + .5) * 5 % 1440 }) or nil
    local whole = book and sentences(say("home.whole", values), book.around_day and say("home.finish", values) or nil) or nil
    return { top = chapter.title, big = say("home.chapter", { left_s = chapter.left_s }),
        say = fits and whole and fits .. "\n" .. whole or fits or whole }
end

local function week_words(facts)
    if not facts.days then return nil end
    local sum, today = 0, 0
    for i, day in ipairs(facts.days) do
        for _j, read_s in ipairs(day) do
            sum = sum + read_s
            if i == #facts.days then today = today + read_s end
        end
    end
    local values = { read_s = sum, today_s = today }
    return { big = sum >= 60 and say("sofar.big", values) or say("home.week_none"), days = facts.days,
        say = sum >= 60 and say("home.seven", values) or nil }
end

-- What each module says of the facts: { top, big, say, days }, false for no place at all, or nil if
-- there is nothing yet. learning: what stands there until then.
local MODULES = {
    { id = ID .. "_book", name = "home.continue", label = "home.continue_label", learning = { "home.no_book", "home.no_book_s" },
        before = { "home.open_book" }, opens_book = true, event = "onShowReadingBook", words = continue_words },
    { id = ID .. "_week", name = "home.your_week", label = "label.week", learning = { "home.learning", "home.learning_s" },
        event = "onShowReadingProfile", rows = 7, words = week_words },
    { id = ID, name = "home.know", label = "home.know_label", learning = { "home.learning", "home.learning_s" },
        event = "onShowReadingProfile",
        words = function(facts) return facts.discovery or facts.line and false end },
}
-- Until 0.8.1 there was a module for today. Today is part of the week now: where that isn't shown,
-- the week takes its place.
local OLD = { id = ID .. "_today", replaced_by = ID .. "_week", name = "home.your_week", label = "label.week",
    learning = MODULES[2].learning, event = "onShowReadingProfile", rows = 7, words = week_words }

local function current(kind)
    local day, last = os.date("%Y-%m-%d"), shown[kind.id]
    local facts = api.facts(refresh_if_new)
    if facts and facts.is_recording then
        local words = kind.words(facts)
        if words == nil then words = { big = say(kind.learning[1]), say = say(kind.learning[2]) } end
        words = words or { is_empty = true }
        words.day = day
        shown[kind.id] = words
    elseif facts or not last or last.day ~= day then
        local before = kind.before or { "home.open", "home.open_s" }
        shown[kind.id] = { day = day, big = say(before[1]), say = before[2] and say(before[2]) or nil, is_invitation = true }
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

    local function align_key(pfx) return (pfx or "") .. ID .. "_align" end

    local function open(ctx)
        local item = kind.opens_book and require("readhistory").hist[1]
        if item and item.file and not item.dim and type(ctx.open_fn) == "function" then
            ctx.open_fn(item.file)
            return true
        end
        local last = shown[ID]
        return open_page(last and last.is_invitation and "onShowReadingProfile" or kind.event)
    end

    local function words_of(ctx)
        if kind.replaced_by and Settings:readSetting((ctx.pfx or "") .. kind.replaced_by .. "_enabled") == true then
            return { is_empty = true }
        end
        return current(kind)
    end

    local function has_drawn(words, pfx)
        drawn[ID] = { words = words, now = function() return words_of({ pfx = pfx }) end }
    end

    local function body(words, w, ctx)
        local scale = Config.getModuleScale(ID, ctx.pfx) * (ctx.landscape_factor or 1)
        local styles = Config.resolveTextStyles(ctx, ID, ELEMENTS)
        local ink = ctx.ink or Chrome.PLAIN_INK
        local align = Config.getAlignment(align_key(ctx.pfx))
        local function face_of(element, size)
            return Style.getTextFace(styles[element], math.max(7, math.floor(size * scale * styles[element].scale)))
        end
        local function text(string_, element, size, color, lines, width)
            local face, bold = face_of(element, size)
            local options = { text = string_, face = face, bold = bold, width = width or w, alignment = width and "left" or align,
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

        -- A row for each day, a mark for each sitting, as in the profile.
        local function rows(days)
            local face, bold = face_of("sentence", Style.FS_DETAIL)
            local labels, label_w, full = {}, 0, FULL_S
            for i, day in ipairs(days) do
                labels[i] = i == #days and say("label.today") or phrases.weekday_short(day.day, _.env())
                local one = TextWidget:new{ text = labels[i], face = face, bold = bold }
                label_w = math.max(label_w, one:getSize().w)
                one:free()
                local sum = 0
                for _j, read_s in ipairs(day) do sum = sum + read_s end
                full = math.max(full, sum)
            end
            label_w = math.ceil(label_w) + 2
            local list = VerticalGroup:new{ align = "left" }
            for i, day in ipairs(days) do
                local row = HorizontalGroup:new{ align = "center",
                    text(labels[i], "sentence", Style.FS_DETAIL, ink.sub, 1, label_w), HorizontalSpan:new{ width = UI.PAD2 } }
                local bar_h = math.max(2, math.floor(row[1]:getSize().h * 0.42))
                local space = math.max(2, math.floor(bar_h / 4))
                local room = w - label_w - UI.PAD2 - space * math.max(0, #day - 1)
                for j, read_s in ipairs(day) do
                    if j > 1 then row[#row + 1] = HorizontalSpan:new{ width = space } end
                    row[#row + 1] = LineWidget:new{ background = ink.blk,
                        dimen = Geom:new{ w = math.max(2, math.floor(room * read_s / full)), h = bar_h } }
                end
                list[i] = row
            end
            -- As wide as the others, whatever was read.
            return HorizontalGroup:new{ list, HorizontalSpan:new{ width = math.max(0, w - list:getSize().w) } }
        end

        local group = VerticalGroup:new{ align = "center", VerticalSpan:new{ width = UI.PAD2 } }
        local function add(widget)
            if #group > 1 then group[#group + 1] = VerticalSpan:new{ width = gap } end
            group[#group + 1] = widget
        end
        if words.top then add(text(words.top, "sentence", Style.FS_DETAIL, ink.sub, 1)) end
        add(text(words.big, "headline", Style.FS_TITLE, ink.blk, HEADLINE_LINES))
        if words.say then add(text(words.say, "sentence", Style.FS_DETAIL, ink.sub, SENTENCE_LINES)) end
        if words.days then
            add(VerticalSpan:new{ width = gap })
            add(rows(words.days))
        end
        group[#group + 1] = VerticalSpan:new{ width = UI.PAD2 }
        return group
    end

    local function put_stop(content, ctx)
        if ctx.kbStops then ctx.kbStops(ID, { { id = ID, widget = content } }) end
    end

    function M.build(w, ctx)
        local words = words_of(ctx)
        has_drawn(words, ctx.pfx)
        if words.is_empty then return nil end
        local function open_it() return open(ctx) end
        local content = InputContainer:new{ rp_w = w, rp_words = words, body(words, w, ctx) }
        local size = content[1]:getSize()
        content.dimen = Geom:new{ x = 0, y = 0, w = size.w, h = size.h }
        content.ges_events = { TapProfile = { GestureRange:new{ ges = "tap",
            range = function() return content.dimen end } } }
        content.onTapProfile = open_it
        if ctx.kbStops then UI.makeFocusable(content, open_it) end
        put_stop(content, ctx)
        return content
    end

    -- True if it says something else now, "rebuild" if that needs another height.
    local function update(content, ctx)
        local words, old = words_of(ctx), content.rp_words
        if is_same(words, old) then return false end
        if words.is_empty then return "rebuild" end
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

    -- An estimate, as in SimpleUI's own modules: one line, two under it and the days.
    function M.getHeight(ctx)
        local scale = Config.getModuleScale(ID, ctx and ctx.pfx) * (ctx and ctx.landscape_factor or 1)
        local styles = Config.resolveTextStyles(ctx, ID, ELEMENTS)
        local function line_h(element, size)
            return Style.faceHeight((Style.getTextFace(styles[element],
                math.max(7, math.floor(size * scale * styles[element].scale)))))
        end
        return 2 * UI.PAD2 + math.floor(UI.PAD2 / 2 * scale) + line_h("headline", Style.FS_TITLE)
            + (2 + (kind.rows or 0)) * line_h("sentence", Style.FS_DETAIL)
    end

    function M.getMenuItems(menu)
        local pfx, refresh, translate = menu.pfx, menu.refresh, menu._ or _
        return Config.buildModuleMenu({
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

-- Whether the reader has the module for today on one of the home screens.
local function has_old()
    local settings = require("infra/sui_store")
    if type(settings.iterateKeys) ~= "function" then return false end
    for key, value in settings:iterateKeys() do
        if value == true and type(key) == "string" and key:sub(-#OLD.id - 8) == OLD.id .. "_enabled" then return true end
    end
    return false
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
        if has_old() then made[#made + 1] = make_module(OLD) end
        for _i, module in ipairs(made) do theirs.register(module) end
    end)
    if ok then registry = theirs else report(err) end
end

return simpleui
