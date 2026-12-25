-- SPDX-License-Identifier: AGPL-3.0-or-later
-- KOReader finds our files when it reads this one, also for a plugin that is switched off.
-- Whoever else reads it may not.
local is_found, _ = pcall(require, "readingprofile_l10n")
if not is_found then _ = require("gettext") end
return {
    -- 0.3.0-beta.1. App stores take "0.3.0-beta.1" for no older than 0.3.0, and would never offer that one.
    version = "0.2.90",
    fullname = _("Reading profile"),
    description = _([[Learns how you read, and quietly tells you when you'll finish. Your history stays on this device.]]),
}
