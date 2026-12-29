[← Design](design.md) · [Contracts](contracts.md) · [Contracts, profile page](contracts-profile.md)

# For other plugins

Your plugin can show what the reading profile says today. It is read-only, and it costs nothing to ask while drawing: the answer is ready or there is none yet.

```lua
local ok, api = pcall(require, "readingprofile_api")
if not ok or api.VERSION ~= 1 then return end

local function show()
    local facts = api.facts(show) -- calls show() once, when there is an answer
    if facts and facts.line then
        print(facts.line.big, facts.line.say)
    end
end
show()
```

Ask in your plugin's `init` or later, not while its `main.lua` is loaded: KOReader makes the plugins find each other only after that.

`api.facts(callback)` returns a table, or `nil, "not_ready"`. `callback` is optional. Pass the same function each time, not a new one per call. It isn't called if there was an answer at once, and it may never come.

| Field | |
|---|---|
| `is_recording` | `false`: the reader has switched recording off, and there is nothing else in the table |
| `line` | `{ big, say }`: the most interesting line of the day and its sentence. `nil` before anything was read |
| `telling` | `{ big, say }`: today's telling, if there is one |
| `type` | The kind of reader, as text: "The Steady Night Owl" |
| `week` | `{ score, band, big, say }`: `big` and `say` are the page's words for it. 50 is the reader's own normal. `band` is `light`, `normal`, `full` or `much`. `nil` in a quiet week, and in the first weeks |
| `today_s`, `last_7_days_s` | Seconds read today, and in the seven days before today |
| `book` | With a book open: `{ left_s, around_day, title }`. `around_day` is the day it may be finished, in days since 1970-01-01, `nil` if that is too uncertain or more than a week ahead. From Wednesday to Saturday, if that day is on the coming weekend, there is also `weekend`: `"likely"` or `"could"`. No `book` for scans and comics, whose pages have no text |
| `last_book` | The book that is open, or else the one opened last: `{ left_s, around_day, weekend, title, is_guess, big, say }`, with the page's words for it. `is_guess` is `true` while the reader's pace isn't settled: say that it is a first guess, or leave it out. For a closed book the time is estimated from the text in the file, so only for EPUB. `nil` if it is finished |
| `last_chapter` | With no book open: `{ left_s, title, fits_before }`, the time left in the chapter when the last book was closed. `fits_before`, in minutes after midnight, is when the reader usually stops in the evening; it is only there if that time still fits before it now |
| `days` | Today and the six days before, the oldest first: `{ day, ... }`, the day as above and then the seconds of each sitting |
| `shelf` | The same days as books on a shelf: `{ days, line }`. A day is `{ day, read_s, band_s, books }`: `band_s` has the seconds in the morning (`m`), at midday (`d`), in the evening (`e`) and at night (`n`). A book is `{ id, title, read_s, place, is_finished }`, the one read longest first. `place`, from 0 to 1, is where the reader was in it at the end of that day, `nil` if that isn’t known. `line` belongs to our own block |
| `questions` | Questions about the reader's own reading, with answers to choose from: `{ id, options, answer, exact, period, title }`, see `readingprofile_quiz.lua` |
| `discovery` | `{ big, say }`: as `line`, but never about the week. `nil` if there is nothing new |
| `chapter` | With a book open that has chapters: `{ left_s }`, the time left in the chapter, rounded like the line and given in seconds, from when the page was turned, or when it came to rest after scrolling. Only while the reader has that line switched on |

Every field but `is_recording` may be missing. Then the profile page doesn't say it either: too little is known. Please show nothing in its place, not a zero. Texts are in KOReader's language and complete. A day begins at 4 am.

- **Titles are private.** `book.title` is one, and the texts in `line` and `telling` may contain one. Show them on the device, but don't log them, save them or send them anywhere.
- Right after KOReader has started there is no answer yet. The history is loaded for you once nobody has touched the device for two seconds. If you asked in a book and it was closed before the answer came, ask again.
- The answer is worked out again when the page turns, and in scroll mode when another page is on top; only `chapter` is new after every step. So don't ask at every page turn unless you show it there.
- New fields may come. A field that changes its meaning changes `VERSION`.
