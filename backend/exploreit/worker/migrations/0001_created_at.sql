-- nowfrog patch (bug B3): keep each photo's upload date apart from `timestamp`, which likes and tag edits move.
-- Additive: old clients never read the column; SELECT * simply returns it too.
ALTER TABLE photos ADD COLUMN created_at INTEGER;
UPDATE photos SET created_at = timestamp WHERE created_at IS NULL;
