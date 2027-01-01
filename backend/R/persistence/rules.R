# The set of rules that data is processed with. One row of meta_pipeline_versions
# stands for one combination of versions.
#
# A version that has processed data is never edited. A change is a new folder, and
# the hash of the files reveals an edit. Rules written in R (serialization,
# validation and normalization) have version constants beside them that must change with them.

# The storage policy in force. Redaction removes what an older one allowed and this one does not.
PRIVACY_POLICY <- "1"

load_rules <- function(definitions_dir, privacy_policy = PRIVACY_POLICY, dictionary = "1") {
  versions <- list(
    privacy_policy = privacy_policy, serialization = SERIALIZATION, validation = VALIDATION,
    dictionary = dictionary, normalization = NORMALIZATION
  )
  list(
    definitions_dir = definitions_dir,
    versions = versions,
    policy = load_storage_policy(definitions_dir, privacy_policy),
    dictionary = load_dictionary(definitions_dir, dictionary),
    validate = validate_record,
    sha256 = definitions_sha256(definitions_dir, definition_folders(privacy_policy, dictionary))
  )
}

definition_folders <- function(privacy_policy, dictionary) {
  file.path(c("storage-policy", "dictionary"), c(privacy_policy, dictionary))
}

# SHA-256 over the name and SHA-256 of every file used, in a fixed order.
definitions_sha256 <- function(definitions_dir, folders) {
  files <- list.files(file.path(definitions_dir, folders), recursive = TRUE, full.names = TRUE)
  names <- substring(files, nchar(definitions_dir) + 2)
  hashes <- vapply(files, function(f) paste0(openssl::sha256(readBin(f, "raw", file.size(f)))), "")
  lines <- sort(paste(names, hashes), method = "radix")
  sha256_text(paste0(lines, "\n", collapse = ""))
}

# The row for these rules, added at their first use. Call inside a transaction.
pipeline_version_id <- function(con, rules) {
  v <- rules$versions
  added <- db_execute(
    con, "INSERT INTO meta_pipeline_versions
            (privacy_policy, serialization, validation, dictionary, normalization,
             definitions_sha256, first_used_at)
          SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7 WHERE NOT EXISTS (
            SELECT 1 FROM meta_pipeline_versions
            WHERE privacy_policy = ?1 AND serialization = ?2 AND validation = ?3
              AND dictionary = ?4 AND normalization = ?5)",
    v$privacy_policy, v$serialization, v$validation, v$dictionary, v$normalization,
    rules$sha256, utc_now()
  )
  found <- db_query(
    con, "SELECT pipeline_version_id, definitions_sha256 FROM meta_pipeline_versions
          WHERE privacy_policy = ? AND serialization = ? AND validation = ?
            AND dictionary = ? AND normalization = ?",
    v$privacy_policy, v$serialization, v$validation, v$dictionary, v$normalization
  )
  if (allows_removed_field(con, rules)) ingest_abort("policy_revoked")
  intact <- added == 0 || used_definitions_intact(con, rules)
  if (found$definitions_sha256 != rules$sha256 || !intact) {
    ingest_abort("definition_changed")
  }
  found$pipeline_version_id
}

# A new combination must not hide an edit of a version that was used in another one,
# so all earlier combinations are checked. One whose files were removed is skipped.
used_definitions_intact <- function(con, rules) {
  used <- db_query(
    con, "SELECT DISTINCT privacy_policy, dictionary, definitions_sha256
          FROM meta_pipeline_versions"
  )
  for (row in seq_len(nrow(used))) {
    folders <- definition_folders(used$privacy_policy[row], used$dictionary[row])
    present <- dir.exists(file.path(rules$definitions_dir, folders)) | basename(folders) == "none"
    if (all(present) &&
          definitions_sha256(rules$definitions_dir, folders) != used$definitions_sha256[row]) {
      return(FALSE)
    }
  }
  TRUE
}

# A field that was removed from history must not come back with older rules.
allows_removed_field <- function(con, rules) {
  removed <- db_query(con, "SELECT DISTINCT operation, field_path FROM meta_redactions")
  any(vapply(seq_len(nrow(removed)), function(row) {
    removed$field_path[row] %in% names(rules$policy[[removed$operation[row]]]$fields)
  }, TRUE))
}
