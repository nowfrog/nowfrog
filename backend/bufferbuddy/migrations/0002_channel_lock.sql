-- BufferBuddy 2.1: remember whether Buffer locked a channel (more channels than the plan allows), so the filler skips it
-- instead of failing with "Actor can not access the specified channels". Additive: one column with a default.
ALTER TABLE channels ADD COLUMN is_locked INTEGER NOT NULL DEFAULT 0;
