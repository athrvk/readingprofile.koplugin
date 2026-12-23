-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The history file: tables, columns, allowed values and share-safe rules.
Pure: no KOReader imports. What each column means: docs/contracts.md and
docs/contracts-profile.md.

    schema.version       integer
    schema.statements    SQL that creates everything; safe to run again
    schema.migrations    [n] = SQL that takes version n to n + 1
    schema.tables        table name = list of column names, in database order
    schema.export_order  tables in the export, in this order
    schema.json_columns  "table.column" = true: a Lua table in memory, JSON
                         text in the database, plain JSON in the export
    schema.enums         "table.column" = list of allowed values
    schema.share_safe    "table.column" = rule, for every column; one without a
                         rule is left out of a share-safe export

Two limits of KOReader's SQLite wrapper shape this file: it cuts statements
at every semicolon, so there are none here, and it binds every Lua number as
a float, so a TEXT column would store 80 as "80.0". Columns that hold numbers
or text (value) therefore have no declared type.

NOT NULL is kept to the bare minimum: one refused row must not cost a batch.
]]

local schema = { version = 4, migrations = {
    { "ALTER TABLE page_view ADD COLUMN chapter_pages_left INTEGER" },
    { "ALTER TABLE prediction ADD COLUMN source TEXT", "ALTER TABLE prediction ADD COLUMN p_stop REAL",
        "ALTER TABLE book ADD COLUMN imported INTEGER",
        -- It was never written, so there is nothing to convert.
        "ALTER TABLE page_view RENAME COLUMN ink_grid TO ink_summary" },
    { "ALTER TABLE page_view ADD COLUMN page_share REAL" },
} }

local ID = "INTEGER PRIMARY KEY AUTOINCREMENT"

-- { column, SQL type, share-safe rule }. meta and model_state are never exported.
local definitions = {
    { "meta", {
        { "key", "TEXT PRIMARY KEY", "drop" },
        { "value", "", "drop" },
    } },
    { "book", {
        { "id", ID, "keep" },
        { "md5", "TEXT NOT NULL UNIQUE", "hash" },
        { "title", "TEXT", "drop" },
        { "authors", "TEXT", "drop" },
        { "language", "TEXT", "keep" },
        { "text_language", "TEXT", "keep" },
        { "series", "TEXT", "drop" },
        { "series_index", "REAL", "drop" },
        { "keywords", "TEXT", "drop" },
        { "format", "TEXT", "keep" },
        { "cre_dom_version", "INTEGER", "keep" },
        { "total_words", "INTEGER", "drop" },
        { "main_end_xp", "TEXT", "drop" },
        { "user_end_xp", "TEXT", "drop" },
        { "first_seen_xp", "TEXT", "drop" },
        { "first_seen_progress", "REAL", "round" },
        { "first_seen_ts", "REAL", "day" },
        { "first_seen_utc_offset_min", "INTEGER", "drop" },
        { "file_mtime", "REAL", "drop" },
        { "file_size", "INTEGER", "drop" },
        { "rating", "INTEGER", "keep" },
        { "imported", "INTEGER", "keep" },
    } },
    { "book_event", {
        { "id", ID, "keep" },
        { "book_id", "INTEGER NOT NULL", "keep" },
        { "ts", "REAL NOT NULL", "day" },
        { "utc_offset_min", "INTEGER", "drop" },
        { "kind", "TEXT NOT NULL", "keep" },
        { "value", "", "keep" },
    } },
    { "toc_snapshot", {
        { "id", ID, "keep" },
        { "book_id", "INTEGER NOT NULL", "keep" },
        { "ts", "REAL NOT NULL", "day" },
        { "utc_offset_min", "INTEGER", "drop" },
        { "toc_hash", "TEXT", "hash" },
        { "ignored_levels", "TEXT", "keep" },
        { "items_json", "TEXT", "drop" },
    } },
    { "layout", {
        { "id", ID, "keep" },
        { "hash", "TEXT NOT NULL UNIQUE", "keep" },
        { "font_face", "TEXT", "keep" },
        { "font_size", "REAL", "keep" },
        { "font_weight", "REAL", "keep" },
        { "word_spacing", "TEXT", "keep" },
        { "hyphenation", "TEXT", "keep" },
        { "embedded_styles", "INTEGER", "keep" },
        { "line_spacing", "REAL", "keep" },
        { "margins", "TEXT", "keep" },
        { "view_mode", "TEXT", "keep" },
        { "visible_pages", "INTEGER", "keep" },
        { "rotation", "INTEGER", "keep" },
        { "screen_w", "INTEGER", "keep" },
        { "screen_h", "INTEGER", "keep" },
        { "dpi", "INTEGER", "keep" },
        { "device_model", "TEXT", "keep" },
    } },
    { "page_view", {
        { "id", ID, "keep" },
        { "book_id", "INTEGER NOT NULL", "keep" },
        { "layout_id", "INTEGER", "keep" },
        { "start_ts", "REAL NOT NULL", "day" },
        { "utc_offset_min", "INTEGER", "drop" },
        -- Place
        { "page", "INTEGER", "drop" },
        { "page_count", "INTEGER", "drop" },
        { "page_label", "TEXT", "drop" },
        { "start_xp", "TEXT", "drop" },
        { "end_xp", "TEXT", "drop" },
        { "progress", "REAL", "round" },
        { "word_offset", "INTEGER", "drop" },
        -- Time
        { "total_s", "REAL", "keep" },
        { "awake_s", "REAL", "keep" },
        { "asleep_s", "REAL", "keep" },
        { "covered_s", "REAL", "keep" },
        { "sleep_count", "INTEGER", "keep" },
        { "longest_sleep_s", "REAL", "keep" },
        { "idle_before_sleep_s", "REAL", "keep" },
        { "awake_before_sleep_s", "REAL", "keep" },
        { "sleep_cause", "TEXT", "keep" },
        { "wake_cause", "TEXT", "keep" },
        { "suspend_setting_s", "REAL", "keep" },
        { "charging_at_sleep", "INTEGER", "keep" },
        -- Movement
        { "entered_by", "TEXT", "keep" },
        { "left_by", "TEXT", "keep" },
        { "turn_method", "TEXT", "keep" },
        { "touched", "INTEGER", "keep" },
        { "layout_changed", "INTEGER", "keep" },
        -- Text counts
        { "counted", "INTEGER", "keep" },
        { "words", "INTEGER", "drop" },
        { "chars", "INTEGER", "drop" },
        { "sentences", "INTEGER", "drop" },
        { "paragraphs", "INTEGER", "drop" },
        { "wl_hist", "TEXT", "drop" },
        { "sl_hist", "TEXT", "drop" },
        { "quotes", "INTEGER", "drop" },
        { "digits", "INTEGER", "drop" },
        { "punct", "INTEGER", "drop" },
        { "capitals", "INTEGER", "drop" },
        { "cjk_chars", "INTEGER", "drop" },
        { "uncommon_words", "INTEGER", "drop" },
        { "images", "INTEGER", "drop" },
        { "tables", "INTEGER", "drop" },
        { "ink_summary", "TEXT", "drop" },
        { "feature_version", "INTEGER", "keep" },
        -- Since version 2. New columns go last, where ALTER TABLE puts them.
        { "chapter_pages_left", "INTEGER", "drop" },
        -- Since version 4.
        { "page_share", "REAL", "keep" },
    } },
    { "reader_event", {
        { "id", ID, "keep" },
        { "book_id", "INTEGER", "keep" },
        { "page_view_id", "INTEGER", "keep" },
        { "ts", "REAL NOT NULL", "day" },
        { "utc_offset_min", "INTEGER", "drop" },
        { "kind", "TEXT NOT NULL", "keep" },
        { "value", "", "keep" },
        { "duration_s", "REAL", "keep" },
        { "idle_s", "REAL", "keep" },
    } },
    { "coverage", {
        { "id", ID, "keep" },
        { "ts", "REAL NOT NULL", "day" },
        { "utc_offset_min", "INTEGER", "drop" },
        { "kind", "TEXT NOT NULL", "keep" },
        { "value", "", "drop" },
    } },
    { "prediction", {
        { "id", ID, "keep" },
        { "ts", "REAL NOT NULL", "day" },
        { "utc_offset_min", "INTEGER", "drop" },
        { "book_id", "INTEGER", "keep" },
        { "page_view_id", "INTEGER", "keep" },
        { "kind", "TEXT NOT NULL", "keep" },
        { "model_version", "TEXT", "keep" },
        { "weights_version", "INTEGER", "keep" },
        { "target_xp", "TEXT", "drop" },
        { "words_left", "INTEGER", "drop" },
        { "pages_left", "INTEGER", "drop" },
        { "pace_s_per_word", "REAL", "drop" },
        { "low_s", "REAL", "keep" },
        { "mid_s", "REAL", "keep" },
        { "high_s", "REAL", "keep" },
        { "sitting_elapsed_s", "REAL", "keep" },
        { "usual_sitting_s", "REAL", "keep" },
        { "shown_key", "TEXT", "keep" },
        { "shown_value", "REAL", "drop" },
        { "shown_text", "TEXT", "drop" },
        { "visible", "INTEGER", "keep" },
        { "koreader_avg_time", "REAL", "keep" },
        { "koreader_pages_left", "INTEGER", "drop" },
        { "source", "TEXT", "keep" },
        { "p_stop", "REAL", "round" },
    } },
    { "perf", {
        { "id", ID, "keep" },
        { "ts", "REAL NOT NULL", "day" },
        { "utc_offset_min", "INTEGER", "drop" },
        { "kind", "TEXT NOT NULL", "keep" },
        { "value_ms", "REAL", "keep" },
        { "worst_ms", "REAL", "keep" },
        { "value", "", "drop" },
    } },
    { "model_state", {
        { "key", "TEXT PRIMARY KEY", "drop" },
        { "model_version", "TEXT", "drop" },
        { "weights_version", "INTEGER", "drop" },
        { "json", "TEXT", "drop" },
        { "updated_ts", "REAL", "drop" },
    } },
}

local indexes = {
    "book_event (book_id)",
    "toc_snapshot (book_id)",
    "page_view (book_id, start_ts)",
    "page_view (start_ts)",
    "reader_event (page_view_id)",
    "reader_event (book_id, ts)",
    "coverage (ts)",
    "prediction (book_id, ts)",
    "prediction (page_view_id)",
}

schema.export_order = { "book", "layout", "toc_snapshot", "book_event", "coverage",
    "page_view", "reader_event", "prediction", "perf" }

schema.json_columns = {
    ["toc_snapshot.ignored_levels"] = true,
    ["toc_snapshot.items_json"] = true,
    ["page_view.wl_hist"] = true,
    ["page_view.sl_hist"] = true,
    ["model_state.json"] = true,
}

local moves = { "forward", "back", "jump", "open", "close", "sleep", "rerender" }
local causes = { "button", "cover", "software", "unknown" }

schema.enums = {
    ["book_event.kind"] = { "open", "close", "status", "end_reached", "dom_version", "highlights", "notes" },
    ["layout.view_mode"] = { "page", "scroll" },
    ["page_view.entered_by"] = moves,
    ["page_view.left_by"] = moves,
    ["page_view.turn_method"] = { "tap", "swipe", "key", "auto" },
    ["page_view.sleep_cause"] = causes,
    ["page_view.wake_cause"] = causes,
    ["reader_event.kind"] = {
        -- On the page
        "dictionary", "wikipedia", "translate", "highlight", "note", "bookmark", "menu_top",
        "menu_bottom", "toc", "search", "link", "footnote", "overlay",
        -- Surroundings
        "status_bar", "frontlight", "warmth", "night_mode", "battery", "charging", "wifi",
        "room_light",
        -- Device
        "sleep", "wake",
    },
    ["coverage.kind"] = { "app_start", "app_stop", "plugin_on", "plugin_off", "recorder_error",
        "clock_jump" },
    ["prediction.kind"] = { "chapter_eta", "koreader_chapter", "stop" },
    ["prediction.shown_key"] = { "learning", "ends_at", "left", "none", "last_page", "short",
        "long_ends_at", "long_left", "here" },
    ["perf.kind"] = { "count_page", "count_chapter", "model_update", "flush", "flush_durable",
        "db_bytes", "versions" },
}

schema.tables = {}
schema.share_safe = {}
schema.statements = {}

for _, definition in ipairs(definitions) do
    local name, columns = definition[1], definition[2]
    local names, sql = {}, {}
    for i, column in ipairs(columns) do
        names[i] = column[1]
        sql[i] = column[2] == "" and column[1] or (column[1] .. " " .. column[2])
        schema.share_safe[name .. "." .. column[1]] = column[3]
    end
    schema.tables[name] = names
    schema.statements[#schema.statements + 1] =
        "CREATE TABLE IF NOT EXISTS " .. name .. " (" .. table.concat(sql, ", ") .. ")"
end

for _, index in ipairs(indexes) do
    local name = index:gsub("[(,)]", ""):gsub(" ", "_")
    schema.statements[#schema.statements + 1] =
        "CREATE INDEX IF NOT EXISTS idx_" .. name .. " ON " .. index
end

return schema
