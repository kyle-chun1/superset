# What is inside an encrypted backup: an ordinary tar file with exactly two members, the
# description and the database. Any tar program can open it after decryption. Superset writes and
# reads the format itself, because it accepts nothing else: no folders, links, other names or
# repeated members, and nothing larger than announced.

ARCHIVE_MANIFEST <- "manifest.json"
ARCHIVE_DATABASE <- "superset.sqlite"
ARCHIVE_MANIFEST_BYTES <- 1024^2
# The largest number that the size field of the format holds.
ARCHIVE_DATABASE_BYTES <- 8^11 - 1
TAR_BLOCK <- 512

archive_bytes <- function(manifest, database) {
  padded <- function(n) TAR_BLOCK * (1 + ceiling(n / TAR_BLOCK))
  padded(manifest) + padded(database) + 2 * TAR_BLOCK
}

write_archive <- function(out, manifest, database) {
  text <- charToRaw(enc2utf8(manifest))
  size <- file.size(database)
  if (size > ARCHIVE_DATABASE_BYTES || length(text) > ARCHIVE_MANIFEST_BYTES) {
    maintenance_abort("too_large")
  }
  writeBin(c(tar_header(ARCHIVE_MANIFEST, length(text)), text, tar_padding(length(text))), out)
  writeBin(tar_header(ARCHIVE_DATABASE, size), out)
  input <- file(database, "rb", raw = TRUE)
  on.exit(close(input))
  sent <- 0
  repeat {
    chunk <- readBin(input, "raw", STREAM_BYTES)
    if (length(chunk) == 0) break
    writeBin(chunk, out)
    sent <- sent + length(chunk)
  }
  if (sent != size) maintenance_abort("file_changed")
  writeBin(c(tar_padding(size), raw(2 * TAR_BLOCK)), out)
}

tar_padding <- function(size) raw((TAR_BLOCK - size %% TAR_BLOCK) %% TAR_BLOCK)

octal <- function(number, digits) {
  text <- character(digits)
  for (i in digits:1) {
    text[i] <- as.character(number %% 8)
    number <- number %/% 8
  }
  paste(text, collapse = "")
}

# One name, readable by its owner only, and no user, time or place.
tar_header <- function(name, size) {
  field <- function(text, width) c(charToRaw(text), raw(width - nchar(text)))
  header <- c(
    field(name, 100), field("0000600", 8), field("0000000", 8), field("0000000", 8),
    field(octal(size, 11), 12), field("00000000000", 12), charToRaw(strrep(" ", 8)),
    charToRaw("0"), raw(100), field("ustar", 6), charToRaw("00"), raw(247)
  )
  header[149:156] <- c(charToRaw(octal(sum(as.integer(header)), 6)), as.raw(c(0, 32)))
  header
}

# Read the archive into `folder` and return the description as text. `space` is what the disk can
# take. Nothing in the archive decides about a path: both files get the names above.
read_archive <- function(input, folder, space) {
  take <- function(n) {
    bytes <- if (n > 0) readBin(input, "raw", n) else raw()
    if (length(bytes) != n) maintenance_abort("archive_invalid")
    bytes
  }
  member <- function(name, limit) {
    header <- take(TAR_BLOCK)
    size <- suppressWarnings(strtoi(rawToChar(header[125:128]), 8L) * 8^7 +
                               strtoi(rawToChar(header[129:135]), 8L))
    # The one header that is allowed is the one that would be written for this name and size.
    if (is.na(size) || !identical(header, tar_header(name, size))) {
      maintenance_abort("archive_invalid")
    }
    if (size > limit) maintenance_abort(if (size > space) "space_low" else "archive_invalid")
    size
  }
  end_of_member <- function(size) {
    if (any(take(length(tar_padding(size))) != 0)) maintenance_abort("archive_invalid")
  }

  size <- member(ARCHIVE_MANIFEST, ARCHIVE_MANIFEST_BYTES)
  manifest <- rawToChar(take(size))
  end_of_member(size)
  size <- member(ARCHIVE_DATABASE, min(space, ARCHIVE_DATABASE_BYTES))
  out <- file(file.path(folder, ARCHIVE_DATABASE), "wb")
  on.exit(close(out))
  left <- size
  while (left > 0) {
    chunk <- take(min(left, STREAM_BYTES))
    writeBin(chunk, out)
    left <- left - length(chunk)
  }
  end_of_member(size)
  if (any(take(2 * TAR_BLOCK) != 0) || length(readBin(input, "raw", 1)) != 0) {
    maintenance_abort("archive_invalid")
  }
  manifest
}
