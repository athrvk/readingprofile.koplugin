-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Model files: trained weights and starting values, apart from the code. Finds them,
checks them, and says which one is used. The format: docs/contracts.md.

A file is data. Nothing in it is ever run, and nothing in it is believed before it
was checked. What the log gets is a fixed text, never a name or a path.

Checking one file. Pure, but for the checksum if none is given:

    models.read(bytes, new_hash) -> params | nil, err     all at once
    r = models.reader(read, size, new_hash)               read(n) -> the next bytes, or nil
    r:step() -> done                                      then r.params, or r.err; r.checksum
    models.fits(params, entry) -> true | nil, err         made for this version of the code?
    models.pick(files, kept, how) -> used | nil, candidate | nil, base | nil, against

new_hash() -> feed; feed(bytes) takes more, feed() gives the hex digits. KOReader's
sha2.sha256 is one, and is taken if there is none.

The files of this device:

    s = models.shelf({ shipped = folder, own = folder, modules, kept, log })
        modules  [NAME] = { module, all_languages, no_trial }
        kept     what s:state() gave last time
    s:look() -> has_work             two folder listings. Files seen before aren't opened again
    s:slice() -> more                reads a piece of a file: one that is wanted, or a new one to check
    s:files(is_new) -> { [NAME] = params } | nil      what to use; a name that is missing: the
                                     built-in values. is_new: nothing was read yet, so there is
                                     nothing to try a file on. nil: call slice(), then ask again
    s:candidate(pages) -> { name, params, version, checksum, against, base = { params } | nil } | nil
                                     a file to be tried next, and what else to try it against:
                                     without params the built-in values. nil, true: call
                                     slice(), then ask again
    s:has_files() -> boolean         does it know of any?
    s:judged(candidate, result, pages) -> is_used       what readingprofile_trial said
    s:uses_own() -> boolean          is any file from the reader's own folder in use?
    s:go_back()                      to the shipped files, for good: only a newer own file is tried again
    s:state() -> table               JSON-safe, for the store

Only slice() reads files, so nothing else takes long.

all_languages: the model is one for all books, so only a file for "*" will do.
no_trial: the saved history can't tell which file is better. The newest is used.
]]

local ffi = require("ffi")
local jsonl = require("readingprofile_jsonl")
local textstats = require("readingprofile_textstats")
local trial = require("readingprofile_trial")

local models = { FORMAT = 1 }

local MAX_FILE = 1024 * 1024
models.MAX_FILE = MAX_FILE
local MAX_HEADER = 16 * 1024
local MAX_PARAMS, MAX_TENSORS, MAX_NUMBERS = 256, 64, 1e6
local MAX_VERSION = 2 ^ 53 - 1
local MAX_LANGUAGES, MAX_CREDITS = 200, 100
-- "RPMODEL 1 ", 64 digits and the line break.
local FIRST_LINE = 75
-- One step reads this many bytes, or looks at this many numbers.
local CHUNK = 32 * 1024
local CHUNK_NUMBERS = 32 * 1024
-- Files looked at in one folder.
local MAX_FILES = 32

local BYTES = { f32 = 4, i8 = 1 }

-- The checks ---------------------------------------------------------------------------

local function whole(value, low, high)
    return type(value) == "number" and value >= low and value <= high and value % 1 == 0
end

local function finite(value)
    return type(value) == "number" and value - value == 0
end

local function is_name(value, longest)
    return type(value) == "string" and #value <= longest and value:find("^[a-z][a-z0-9_]*$") ~= nil
end

-- The length of a list, nil for anything else. An empty object can't be told from one.
local function length(value, most)
    if type(value) ~= "table" or value == jsonl.null then return nil end
    local count = 0
    for _ in pairs(value) do count = count + 1 end
    return count == #value and count <= most and count or nil
end

-- A list in which `is_right` holds for every item.
local function list_of(value, most, is_right)
    local count = length(value, most)
    for i = 1, count or 0 do
        if not is_right(value[i]) then return nil end
    end
    return count
end

-- The header, copied field by field: only what we know gets further. The second
-- result says how the tensors lie in the file.
local function read_header(text)
    local h = jsonl.decode(text)
    if not h or text:sub(1, 1) ~= "{" then return nil, "the header can't be read" end
    if h.format ~= models.FORMAT then return nil, "another format in the header" end
    if not is_name(h.model, 32) then return nil, "no model name" end
    if not whole(h.weights_version, 1, MAX_VERSION) then return nil, "no weights version" end
    if not whole(h.feature_version, 1, MAX_VERSION) then return nil, "no feature version" end
    local languages = list_of(h.languages, MAX_LANGUAGES, function(lang)
        return lang == "*" or type(lang) == "string" and lang:find("^%l%l%l?$") ~= nil
    end)
    if not languages or languages < 1 then return nil, "no languages" end
    for _, lang in ipairs(h.languages) do
        if lang == "*" and languages > 1 then return nil, "all languages and some languages" end
    end
    if not list_of(h.credits, MAX_CREDITS, function(text_of) return type(text_of) == "string" end) then
        return nil, "no credits"
    end
    if type(h.licence) ~= "string" or h.licence == "" then return nil, "no licence" end

    local params = { model = h.model, weights_version = h.weights_version, feature_version = h.feature_version,
        languages = h.languages, credits = h.credits, licence = h.licence, params = {}, tensors = {} }
    if type(h.params) ~= "table" or h.params == jsonl.null then return nil, "no params" end
    local count = 0
    for name, value in pairs(h.params) do
        count = count + 1
        if count > MAX_PARAMS then return nil, "too many params" end
        if not is_name(name, 64) or not finite(value) then return nil, "a param isn't right" end
        params.params[name] = value
    end

    local tensors = length(h.tensors, MAX_TENSORS)
    if not tensors then return nil, "no tensors, or too many" end
    local pieces, numbers, bytes = {}, 0, 0
    for i = 1, tensors do
        local t = h.tensors[i]
        if type(t) ~= "table" or not is_name(t.name, 64) or params.tensors[t.name] then
            return nil, "a tensor without a name of its own"
        end
        local width = type(t.dtype) == "string" and BYTES[t.dtype]
        if not width then return nil, "an unknown kind of numbers" end
        local is_small = t.dtype == "i8"
        if is_small and not (finite(t.scale) and t.scale > 0) or not is_small and t.scale ~= nil then
            return nil, "a tensor's scale isn't right"
        end
        local dimensions = list_of(t.shape, 4, function(n) return whole(n, 1, MAX_NUMBERS) end)
        if not dimensions or dimensions < 1 then return nil, "a tensor's shape isn't right" end
        local n = 1
        for _, size in ipairs(t.shape) do n = n * size end -- at most 1e24: still a number
        numbers = numbers + n
        if numbers > MAX_NUMBERS then return nil, "too many numbers" end
        local tensor = { shape = t.shape, scale = t.scale }
        params.tensors[t.name] = tensor
        pieces[i] = { tensor = tensor, count = n, width = width, at = bytes }
        bytes = bytes + n * width
    end
    pieces.bytes = bytes
    return params, pieces
end

local Reader = {}
Reader.__index = Reader

function models.reader(read, size, new_hash)
    local r = setmetatable({ read = read, size = size, chunks = {}, got = 0, step_of = "bytes" }, Reader)
    if not whole(size, 0, math.huge) then
        r:refuse("the size isn't known")
    elseif size > MAX_FILE then
        r:refuse("larger than a model file may be")
    elseif size < FIRST_LINE then
        r:refuse("too short")
    else
        r.feed = (new_hash or require("ffi/sha2").sha256)()
    end
    return r
end

function Reader:refuse(err)
    self.err, self.params, self.pieces = err, nil, nil
    self.step_of, self.chunks, self.bytes, self.read = nil, nil, nil, nil
end

local steps = {}

function steps.bytes(r)
    local chunk = r.read(CHUNK)
    if chunk and chunk ~= "" then
        r.got = r.got + #chunk
        -- It grew since we asked for its size.
        if r.got > r.size then return r:refuse("it changed while it was read") end
        r.chunks[#r.chunks + 1] = chunk
        if #r.chunks > 1 then return r.feed(chunk) end
        if chunk:sub(1, 8) ~= "RPMODEL " then return r:refuse("not a model file") end
        local format, checksum = chunk:match("^RPMODEL (%d+) (%x+)\n")
        if format and tonumber(format) ~= models.FORMAT then return r:refuse("another format") end
        if format ~= "1" or #checksum ~= 64 or checksum:find("%u") then
            return r:refuse("the first line isn't right")
        end
        r.checksum = checksum
        return r.feed(chunk:sub(FIRST_LINE + 1))
    end
    if r.got ~= r.size then return r:refuse("it changed while it was read") end
    if r.feed() ~= r.checksum then return r:refuse("damaged: the checksum is another one") end
    r.bytes, r.chunks, r.read, r.feed = table.concat(r.chunks), nil, nil, nil
    r.step_of = "header"
end

function steps.header(r)
    local head = r.bytes:sub(FIRST_LINE + 1, FIRST_LINE + MAX_HEADER + 1)
    local line_end = head:find("\n", 1, true)
    if not line_end then return r:refuse("no header, or one that is too long") end
    local params, pieces = read_header(head:sub(1, line_end - 1))
    if not params then return r:refuse(pieces) end
    r.from = FIRST_LINE + line_end
    if #r.bytes - r.from ~= pieces.bytes then return r:refuse("not as long as its header says") end
    r.found, r.pieces, r.piece, r.at = params, pieces, 1, 0
    r.step_of = "numbers"
end

function steps.numbers(r)
    local piece = r.pieces[r.piece]
    if not piece then
        r.params, r.bytes, r.pieces, r.step_of = r.found, nil, nil, nil
        return
    end
    if r.at == 0 then
        piece.tensor.data = ffi.new(piece.width == 4 and "float[?]" or "int8_t[?]", piece.count)
    end
    -- Copied, never read in place: a float at an odd address stops some processors.
    local data, from = piece.tensor.data, r.at
    local count = math.min(CHUNK_NUMBERS, piece.count - from)
    ffi.copy(data + from, ffi.cast("const char *", r.bytes) + r.from + piece.at + from * piece.width,
        count * piece.width)
    local wrong = 0
    if piece.width == 4 then
        -- A number less itself is 0, but not for infinity and NaN.
        for i = from, from + count - 1 do
            if data[i] - data[i] ~= 0 then wrong = wrong + 1 end
        end
    end
    if wrong > 0 then return r:refuse("a number that is none") end
    r.at = from + count
    if r.at == piece.count then r.piece, r.at = r.piece + 1, 0 end
end

function Reader:step()
    if self.step_of then steps[self.step_of](self) end
    return self.step_of == nil
end

function models.read(bytes, new_hash)
    if type(bytes) ~= "string" then return nil, "no bytes" end
    local at = 1
    local r = models.reader(function(n)
        local chunk = bytes:sub(at, at + n - 1)
        at = at + n
        return chunk
    end, #bytes, new_hash)
    while not r:step() do end -- luacheck: ignore
    return r.params, r.err
end

function models.fits(params, entry)
    if not entry then return nil, "for a model that isn't here" end
    if params.feature_version ~= textstats.FEATURE_VERSION then return nil, "made with other text counts" end
    if entry.all_languages and params.languages[1] ~= "*" then return nil, "not for all languages" end
    local ok, fits = pcall(entry.module.check, params)
    if not ok or not fits then return nil, "its model refuses it" end
    return true
end

-- Which one is used ------------------------------------------------------------------------

--[[
files  the usable files of one model: { place = "shipped"|"own", version, checksum }
kept   { using = checksum | nil for the built-in values, sent_back = version | nil,
         tried = { [checksum] = { against, verdict, pages } } }
how    { takes_newest = boolean, pages = rows of history }

A candidate must do as well as the file in use, and as well as `base`: for one of the
reader's own the shipped file, unless that was worse here, else the built-in values. (It may
never have been tried: one that is older than the file in use isn't.) Each may be 2% worse without being noticed, and against the one in use alone that would add up,
file after file. base is a file or "built_in", nil if it is the one in use. against names
both, for a verdict holds only for them.
]]
local BUILT_IN = "built_in"

local function base_for(candidate, list, used, tried)
    local base
    for _, file in ipairs(candidate.place == "own" and list or {}) do
        local verdict = tried[file.checksum] and tried[file.checksum].verdict
        if not base and file.place == "shipped" and verdict ~= "worse" then base = file end
    end
    local base_name, used_name = base and base.checksum or BUILT_IN, used and used.checksum or BUILT_IN
    if base_name == used_name then return nil, used_name end
    return base or BUILT_IN, used_name .. " " .. base_name
end

function models.pick(files, kept, how)
    local list = {}
    for _, file in ipairs(files) do
        if file.place == "shipped" or file.version > (kept.sent_back or 0) then list[#list + 1] = file end
    end
    table.sort(list, function(a, b)
        if a.version ~= b.version then return a.version > b.version end
        if a.place ~= b.place then return a.place == "shipped" end
        return a.checksum < b.checksum
    end)
    if how.takes_newest then return list[1], nil end

    local tried = kept.tried or {}
    local used, fallback
    for _, file in ipairs(list) do
        local verdict = tried[file.checksum] and tried[file.checksum].verdict
        if file.checksum == kept.using then used = used or file end
        if verdict == "good_enough" then fallback = fallback or file end
    end
    -- The file in use is gone. The best one that was good enough before, or the built-in
    -- values; what a new plugin version brought instead has to be tried like any other.
    if kept.using and not used then used = fallback end

    for _, file in ipairs(list) do
        if used and file.version <= used.version then break end
        local last = tried[file.checksum]
        local base, against = base_for(file, list, used, tried)
        if not last or last.against ~= against
            -- Too little to tell last time. Now there is twice as much.
            or last.verdict == "undecided" and (how.pages or 0) >= 2 * math.max(1, last.pages) then
            return used, file, base, against
        end
    end
    return used, nil
end

-- The shelf ------------------------------------------------------------------------------------

local Shelf = {}
Shelf.__index = Shelf

local PLACES = { "shipped", "own" }

-- What the verdicts about files depend on, apart from the files.
local function code_version(modules)
    local names = {}
    for name, entry in pairs(modules) do names[#names + 1] = name .. "=" .. tostring(entry.module.VERSION) end
    table.sort(names)
    return string.format("%d %d %s %s", models.FORMAT, textstats.FEATURE_VERSION, trial.VERSION,
        table.concat(names, " "))
end

-- The saved state may be anything. What isn't right is forgotten, and found out again.
local function checked_kept(kept, modules, code)
    local fresh = { code = code, files = {}, models = {} }
    for name in pairs(modules) do fresh.models[name] = { tried = {} } end
    if type(kept) ~= "table" or type(kept.models) ~= "table" then return fresh end
    local same_code = kept.code == code
    for name, own in pairs(fresh.models) do
        local old = kept.models[name]
        if type(old) == "table" then
            if type(old.using) == "string" then own.using = old.using end
            if whole(old.sent_back, 1, MAX_VERSION) then own.sent_back = old.sent_back end
            for checksum, t in pairs(same_code and type(old.tried) == "table" and old.tried or {}) do
                if type(checksum) == "string" and type(t) == "table" and type(t.against) == "string"
                    and type(t.verdict) == "string" and finite(t.pages) then
                    own.tried[checksum] = { against = t.against, verdict = t.verdict, pages = t.pages }
                end
            end
        end
    end
    for id, file in pairs(same_code and type(kept.files) == "table" and kept.files or {}) do
        if type(id) == "string" and type(file) == "table" and finite(file.size) and finite(file.mtime)
            and (type(file.err) == "string" or fresh.models[file.model or false]
                and whole(file.version, 1, MAX_VERSION) and type(file.checksum) == "string") then
            fresh.files[id] = { size = file.size, mtime = file.mtime, err = file.err, model = file.model,
                version = file.version, checksum = file.checksum }
        end
    end
    return fresh
end

function models.shelf(options)
    local s = setmetatable({ modules = options.modules, folders = { shipped = options.shipped, own = options.own },
        new_hash = options.new_hash, log = options.log or function() end, todo = {}, loaded = {} }, Shelf)
    s.kept = checked_kept(options.kept, s.modules, code_version(s.modules))
    return s
end

function Shelf:state()
    return self.kept
end

function Shelf:has_files()
    return self.todo[1] ~= nil or next(self.kept.files) ~= nil
end

-- { name, size, mtime } of the plain files in a folder. None if it isn't there.
local function list_folder(folder)
    local lfs = require("libs/libkoreader-lfs")
    local files = {}
    if not folder or lfs.attributes(folder, "mode") ~= "directory" then return files end
    local names = {}
    for name in lfs.dir(folder) do
        if name:sub(1, 1) ~= "." then names[#names + 1] = name end
    end
    table.sort(names)
    for _, name in ipairs(names) do
        if #files == MAX_FILES then break end
        local found = lfs.attributes(folder .. "/" .. name)
        if found and found.mode == "file" then
            files[#files + 1] = { name = name, size = found.size, mtime = found.modification }
        end
    end
    return files
end

function Shelf:look()
    local before, now = self.kept.files, {}
    self:close()
    self.todo, self.to_load = {}, nil
    for _, place in ipairs(PLACES) do
        local ok, list = pcall(list_folder, self.folders[place])
        for _, file in ipairs(ok and list or {}) do
            local id = place .. "/" .. file.name
            local known = before[id]
            if known and known.size == file.size and known.mtime == file.mtime then
                now[id] = known
            else
                self.todo[#self.todo + 1] = { id = id, size = file.size, mtime = file.mtime }
            end
        end
    end
    self.kept.files = now
    if not self.todo[1] then self:forget() end
    return self.todo[1] ~= nil
end

-- Verdicts on files that are gone.
function Shelf:forget()
    local there = {}
    for _, file in pairs(self.kept.files) do there[file.checksum or ""] = true end
    for _, own in pairs(self.kept.models) do
        for checksum in pairs(own.tried) do
            if not there[checksum] then own.tried[checksum] = nil end
        end
    end
end

function Shelf:path(id)
    local place, name = id:match("^(%l+)/(.*)$")
    return self.folders[place] .. "/" .. name
end

function Shelf:close()
    if self.handle then self.handle:close() end
    self.reading, self.handle = nil, nil
end

-- One step of reading a file. When it is through: true, and the reader, or nil if the
-- file can't be read.
function Shelf:read(id, size)
    if not self.reading then
        self.handle = io.open(self:path(id), "rb")
        if not self.handle then return true, nil end
        self.reading = models.reader(function(n) return self.handle:read(n) end, size, self.new_hash)
    end
    local r = self.reading
    local ok, done = pcall(r.step, r)
    if ok and not done then return false end
    self:close()
    return true, ok and r or nil
end

function Shelf:finish(file, params, err, checksum)
    local fits
    if params then fits, err = models.fits(params, self.modules[params.model]) end
    local entry = { size = file.size, mtime = file.mtime }
    if fits then
        entry.model, entry.version, entry.checksum = params.model, params.weights_version, checksum
    else
        entry.err = err or "it can't be read"
        self.log("a model file was ignored: " .. entry.err)
    end
    self.kept.files[file.id] = entry
end

function Shelf:slice()
    if self.to_load then
        self:load_step()
    elseif self.todo[1] then
        local file = self.todo[1]
        local is_done, r = self:read(file.id, file.size)
        if is_done then
            table.remove(self.todo, 1)
            self:finish(file, r and r.params, r and r.err, r and r.checksum)
            if not self.todo[1] then self:forget() end
        end
    end
    return self.to_load ~= nil or self.todo[1] ~= nil
end

function Shelf:usable(name)
    local list = {}
    for id, file in pairs(self.kept.files) do
        if file.model == name then
            list[#list + 1] = { id = id, place = id:match("^%l+"), version = file.version, checksum = file.checksum }
        end
    end
    return list
end

-- The params of a file that was found good before; nil: they have to be read first.
function Shelf:load(file)
    local params = self.loaded[file.checksum]
    if not params and self.to_load ~= file.id then
        -- A check that was begun starts again later.
        self:close()
        self.to_load = file.id
    end
    return params
end

-- It is checked again: it may have been changed without a trace, and then it is no longer
-- the one we know.
function Shelf:load_step()
    local id = self.to_load
    local entry = self.kept.files[id]
    local is_done, r = self:read(id, entry.size)
    if not is_done then return end
    self.to_load = nil
    if r and r.params and r.checksum == entry.checksum and models.fits(r.params, self.modules[entry.model]) then
        self.loaded[entry.checksum] = r.params
    else
        self.kept.files[id] = nil
        self.log("a model file was ignored: it changed or can't be read")
    end
end

-- A new version of the plugin may have touched every file. Without this check the built-in
-- values would step in for a moment, and all that was learned would be thrown away.
function Shelf:is_waiting(is_new)
    if not self.todo[1] then return false end
    if is_new then return true end
    for name, own in pairs(self.kept.models) do
        local is_there = own.using == nil
        for _, file in ipairs(self:usable(name)) do is_there = is_there or file.checksum == own.using end
        if not is_there then return true end
    end
    return false
end

function Shelf:files(is_new)
    if self:is_waiting(is_new) then return nil end
    local all, loaded = {}, {}
    for name, entry in pairs(self.modules) do
        local used = models.pick(self:usable(name), self.kept.models[name], { takes_newest = is_new or entry.no_trial })
        local params = used and self:load(used)
        if used and not params then return nil end
        all[name] = { checksum = used and used.checksum, params = params }
    end
    local result = {}
    for name, own in pairs(self.kept.models) do
        local used = all[name]
        own.using, result[name] = used.checksum, used.params
        if used.checksum then
            loaded[used.checksum] = used.params
            if is_new then own.tried[used.checksum] = { against = "nothing", verdict = "good_enough", pages = 0 } end
        end
    end
    -- The others would only take up memory.
    self.loaded = loaded
    return result
end

function Shelf:candidate(pages)
    for name, entry in pairs(self.modules) do
        if not entry.no_trial then
            local _, file, base, against = models.pick(self:usable(name), self.kept.models[name], { pages = pages })
            if file then
                local params = self:load(file)
                -- One at a time: asking for the second would begin the first anew.
                local base_params = params and type(base) == "table" and self:load(base) or nil
                if not params or type(base) == "table" and not base_params then return nil, true end
                return { name = name, params = params, version = file.version, checksum = file.checksum,
                    against = against, base = base and { params = base_params } }
            end
        end
    end
    return nil
end

function Shelf:judged(candidate, result, pages)
    local own = self.kept.models[candidate.name]
    own.tried[candidate.checksum] = { against = candidate.against, verdict = result.verdict, pages = pages or 0 }
    if result.verdict ~= "good_enough" then return false end
    own.using = candidate.checksum
    return true
end

function Shelf:uses_own()
    for name, own in pairs(self.kept.models) do
        local is_own, is_shipped = false, false
        for _, file in ipairs(self:usable(name)) do
            if file.checksum == own.using then
                is_own, is_shipped = is_own or file.place == "own", is_shipped or file.place == "shipped"
            end
        end
        if is_own and not is_shipped then return true end
    end
    return false
end

function Shelf:go_back()
    for name, own in pairs(self.kept.models) do
        local shipped, newest = {}, own.sent_back or 0
        for _, file in ipairs(self:usable(name)) do
            if file.place == "shipped" then
                shipped[#shipped + 1] = file
            else
                newest = math.max(newest, file.version)
            end
        end
        own.sent_back = newest > 0 and newest or nil
        -- The reader asked for it, so it isn't tried first.
        local file = models.pick(shipped, {}, { takes_newest = true })
        own.using = file and file.checksum or nil
        if file then own.tried[file.checksum] = { against = "nothing", verdict = "good_enough", pages = 0 } end
    end
end

return models
