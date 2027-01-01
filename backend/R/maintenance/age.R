# Encryption with the program age (https://age-encryption.org). Everything is encrypted for two
# public keys, and either private identity opens it. Superset never opens an identity file: only
# its path is given to age.

# The ordinary kind, and the longer one that newer versions of age-keygen make by default. It also
# resists quantum computers, and needs age 1.3 or newer for every restoration.
AGE_RECIPIENT <- "^age1(pq1)?[02-9ac-hj-np-z]+$"
is_age_recipient <- function(text) {
  grepl(AGE_RECIPIENT, text) &
    (nchar(text) == 62 | startsWith(text, "age1pq1") & nchar(text) %in% 1900:2000)
}
AGE_HEADER <- "age-encryption.org/v1"
AGE_HEADER_BYTES <- 65536
AGE_STANZAS <- c("X25519", "mlkem768x25519")
STREAM_BYTES <- 8 * 1024^2

age_program <- function(name = "age") {
  found <- Sys.which(name)[[1]]
  if (!nzchar(found)) maintenance_abort("age_missing")
  found
}

# Messages of age are discarded: they name files. The environment is empty, except for what a
# question for the passphrase of an identity file needs.
age_pipe <- function(args, mode) {
  command <- c("env", "-i", "TERM=dumb", age_program(), args)
  pipe(paste(c("exec", shQuote(command), "2>/dev/null"), collapse = " "), mode)
}

# TRUE if age accepts the key. The last characters are a checksum.
recipient_usable <- function(recipient) {
  is_age_recipient(recipient) && identical(
    tryCatch(
      processx::run(
        age_program(), c("-r", recipient, "-o", "/dev/null"), stdin = "/dev/null",
        error_on_status = FALSE, timeout = 30
      )$status,
      error = function(e) 1L
    ), 0L
  )
}

# `write(con)` sends the content. It goes straight to age, so there is no unencrypted file here.
encrypt_stream <- function(recipients, file, write) {
  old <- Sys.umask("077")
  on.exit(Sys.umask(old))
  if (file.exists(file)) maintenance_abort("encryption_failed")
  out <- age_pipe(c(rbind("-r", recipients), "-o", file), "wb")
  sent <- tryCatch(
    {
      write(out)
      TRUE
    },
    maintenance_error = function(e) e, error = function(e) FALSE
  )
  status <- close(out)
  if (inherits(sent, "error")) stop(sent)
  if (!isTRUE(sent) || !is_done(status) || !encrypted_for(file, length(recipients))) {
    maintenance_abort("encryption_failed")
  }
}

# close() gives nothing or 0 if the program ended well.
is_done <- function(status) is.null(status) || identical(as.integer(status), 0L)

# The first lines of an age file name the kind of each recipient, not who it is.
encrypted_for <- function(file, number) {
  end <- age_header_bytes(file)
  lines <- strsplit(rawToChar(readBin(file, "raw", end)), "\n", fixed = TRUE)[[1]]
  kinds <- sub("^-> ([^ ]+) .*$", "\\1", lines[startsWith(lines, "-> ")])
  identical(lines[1], AGE_HEADER) && length(kinds) == number && all(kinds %in% AGE_STANZAS)
}

# The header ends with the line that begins with "---". 1 if there is none.
age_header_bytes <- function(file) {
  start <- readBin(file, "raw", AGE_HEADER_BYTES)
  ends <- which(start == as.raw(10))
  begins <- c(1, ends + 1)
  dashes <- charToRaw("---")
  for (i in seq_along(ends)) {
    line <- start[begins[i]:ends[i]]
    if (length(line) > 3 && identical(line[1:3], dashes)) {
      return(ends[i])
    }
  }
  1L
}

# The exact size of an age file for this much content: header, 16 bytes, and 16 more for each
# 64 KiB. Shows a file that was cut off without any key.
age_bytes <- function(file, content) {
  age_header_bytes(file) + 16 + content + 16 * max(1, ceiling(content / 65536))
}

# `read(con)` takes the content. What it returns counts only if age has verified the whole file.
decrypt_stream <- function(identity, file, read) {
  input <- age_pipe(c("-d", "-i", identity, file), "rb")
  result <- tryCatch(list(value = read(input)), error = identity_error)
  status <- close(input)
  # If age itself failed, the reader only saw the consequence.
  if (!is_done(status) && !identical(result$early, TRUE)) maintenance_abort("decryption_failed")
  if (inherits(result, "error")) stop(result)
  result$value
}
identity_error <- function(e) {
  if (inherits(e, "maintenance_error")) e else {
    structure(
      class = c("maintenance_decryption_failed", "maintenance_error", "error", "condition"),
      list(message = MAINTENANCE_ERRORS$decryption_failed, call = NULL, code = "decryption_failed")
    )
  }
}

# The identity file is never read here. Returns its public key, or NA if age-keygen cannot tell,
# for example because the file is protected by a passphrase.
identity_recipient <- function(identity, source_root) {
  problem <- private_file_problem(identity, source_root, 64 * 1024)
  if (!is.null(problem)) maintenance_abort("identity_unsafe")
  found <- tryCatch(
    processx::run(
      age_program("age-keygen"), c("-y", identity), error_on_status = FALSE, timeout = 30,
      stdin = NULL
    )$stdout,
    error = function(e) ""
  )
  keys <- strsplit(trimws(found), "\n", fixed = TRUE)[[1]]
  if (length(keys) == 1 && is_age_recipient(keys)) keys else NA_character_
}

file_sha256 <- function(path) {
  input <- file(path, "rb", raw = TRUE)
  on.exit(close(input))
  paste0(openssl::sha256(input))
}

# Enough to recognize a public key. The key itself can be 2,000 characters long.
recipient_id <- function(recipient) substr(sha256_text(recipient), 1, 16)
