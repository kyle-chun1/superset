-- Facts about this database file itself, such as the environment it belongs to.
-- Domain tables are deliberately absent until their milestones.
CREATE TABLE app_metadata (
  key   TEXT PRIMARY KEY,
  value TEXT NOT NULL
) STRICT;
