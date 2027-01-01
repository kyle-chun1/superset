# Who can change the keys and the place for backups, and what the system says about the volumes.

# What diskutil says, with invented names.
mac_answers <- function(filevault = TRUE, migration = FALSE, type = "apfs", bus = "USB",
                        device = "disk9s1", listed = device, owners = TRUE) {
  volume <- list(
    FilesystemType = type, DeviceIdentifier = device, VolumeUUID = "SYNTHETIC-1",
    APFSContainerReference = "disk9", Encryption = TRUE,
    APFSPhysicalStores = if (type == "apfs") list(list(APFSPhysicalStore = "disk8s2")),
    ParentWholeDisk = "disk8", GlobalPermissionsEnabled = owners
  )
  container <- if (type == "apfs") {
    list(Containers = list(list(Volumes = list(
      list(DeviceIdentifier = "disk9s7", FileVault = TRUE, CryptoMigrationOn = FALSE),
      list(DeviceIdentifier = listed, FileVault = filevault, CryptoMigrationOn = migration)
    ))))
  }
  read_mac_volume(volume, container, function(disk) list(BusProtocol = bus))
}

test_that("a volume of a Mac counts as encrypted only if it says so for itself", {
  expect_equal(mac_answers(), list(id = "SYNTHETIC-1", disks = "disk8", encrypted = TRUE,
                                   owners = TRUE))
  expect_false(mac_answers(owners = FALSE)$owners)
  expect_true(is.na(mac_answers(owners = NULL)$owners))
  expect_false(mac_answers(filevault = FALSE)$encrypted)
  # Still being encrypted or decrypted, an unknown answer, a snapshot, and another file system. The
  # field "Encryption" is TRUE in all of them: the hardware alone does not ask for a password.
  for (unknown in list(
    mac_answers(migration = TRUE), mac_answers(migration = NULL), mac_answers(filevault = NULL),
    mac_answers(filevault = "yes"), mac_answers(listed = "disk9s3"), mac_answers(type = "hfs")
  )) {
    expect_true(is.na(unknown$encrypted))
  }
  # Nobody knows where a disk image lies.
  expect_equal(mac_answers(bus = "Disk Image")[c("disks", "encrypted")],
               list(disks = NA_character_, encrypted = NA))
})

test_that("a volume of Linux counts as encrypted only if all of it is", {
  read <- function(layers, type = "ext4", uuid = "SYNTHETIC-2") {
    read_linux_volume(type, uuid, layers)
  }
  expect_equal(read("dm-0 crypt\nsdb1 part\nsdb disk\n"),
               list(id = "SYNTHETIC-2", disks = "sdb", encrypted = TRUE, owners = TRUE))
  expect_true(is.na(read("sdb1 part\nsdb disk\n", "exfat")$owners))
  expect_false(read("sdb1 part\nsdb disk\n")$encrypted)
  # Two disks, of which one may have no protection.
  expect_true(is.na(read("vg lvm\ndm-0 crypt\nsda disk\nsdb disk\n")$encrypted))
  for (unknown in list(
    read("loop0 loop\n"), read("dm-0 crypt\nsdb disk\n", "btrfs"), read("x part\n")
  )) {
    expect_equal(unknown, UNKNOWN_VOLUME)
  }
})

test_that("a system that does not answer is unknown", {
  for (answer in list(
    function(...) stop("no program"),
    function(...) list(stdout = "//server/share 1 1 1 1% /Volumes/x\n")
  )) {
    local({
      local_constant("run_tool", answer)
      expect_equal(volume_facts(tempdir()), UNKNOWN_VOLUME)
    })
  }
})

test_that("a path that others can change, or with a link in it, is not safe", {
  base <- normalizePath(local_dir())
  inner <- file.path(base, "a", "b")
  dir.create(inner, recursive = TRUE)
  expect_true(is_safe_path(inner))
  expect_true(is_safe_path(paste0(inner, "/")))
  for (mode in c("777", "770", "757")) {
    for (folder in c(inner, dirname(inner))) {
      Sys.chmod(folder, mode, use_umask = FALSE)
      expect_false(is_safe_path(inner))
      Sys.chmod(folder, "700")
    }
  }
  file.symlink(file.path(base, "a"), file.path(base, "link"))
  for (path in c(file.path(base, "link", "b"), file.path(base, "a", "..", "a", "b"), "a/b",
                 file.path(base, "missing"))) {
    expect_false(is_safe_path(path))
  }
})

test_that("the file with the public keys is used only if nobody else can change it", {
  base <- normalizePath(local_dir())
  folder <- file.path(base, "keys")
  dir.create(folder, mode = "0700")
  file <- file.path(folder, "recipients")
  writeLines(unname(identities()$keys[1:2]), file)
  Sys.chmod(file, "600")
  load <- function(path = file) {
    load_backup_config(c(SUPERSET_BACKUP_RECIPIENTS_FILE = path), repo_root)
  }
  expect_null(load()$problem)
  expect_length(load()$recipients, 2)
  refused <- function(found) {
    expect_match(found$problem, "only you can read and change")
    expect_length(found$recipients, 0)
    expect_no_match(found$problem, base, fixed = TRUE)
  }
  for (mode in c("644", "640", "622", "666")) {
    Sys.chmod(file, mode, use_umask = FALSE)
    refused(load())
  }
  Sys.chmod(file, "600")
  for (unsafe in c(folder, base)) {
    Sys.chmod(unsafe, "777", use_umask = FALSE)
    refused(load())
    Sys.chmod(unsafe, "700")
  }
  link <- file.path(folder, "link")
  file.symlink(file, link)
  refused(load(link))
  file.symlink(folder, file.path(base, "elsewhere"))
  refused(load(file.path(base, "elsewhere", "recipients")))
  refused(load(folder))
  refused(load(file.path(folder, "missing")))
  # Exchanged while it is read.
  local({
    other <- file.path(folder, "other")
    writeLines(unname(identities()$keys[2:3]), other)
    Sys.chmod(other, "600")
    original <- file_identity
    asked <- 0
    local_constant("file_identity", function(path) {
      asked <<- asked + 1
      if (asked == 2) file.rename(other, file)
      original(path)
    })
    refused(load())
  })
})

test_that("other keys are never used without notice, whoever changed the settings", {
  store <- filled_vault()
  back_up(store)
  files <- list.files(store$backup$dir)
  for (pair in list(c("two", "other"), c("one", "other"))) {
    store$backup$recipients <- unname(identities()$keys[pair])
    expect_maintenance_error("recipients_unapproved", back_up(store))
    expect_maintenance_error(
      "recipients_unapproved", delete_now(store, deletion_items("activity id:41"))
    )
    expect_maintenance_error("recipients_unapproved", resume_now(store))
    # The setup is no way around the approval.
    expect_maintenance_error("recipients_unapproved", set_up_destination(
      store$con, store$config, store$backup, repo_root
    ))
  }
  expect_equal(list.files(store$backup$dir), files)
  # The order in the file does not matter.
  store$backup$recipients <- unname(identities()$keys[2:1])
  Sys.sleep(1.1)
  expect_true(back_up(store)$bytes > 0)
  # Both the database and the disk have to agree.
  place <- read_destination(store$backup$dir)
  place$recipients <- paste(rep(strrep("a", 64), 2), collapse = ",")
  write_private_json(place, file.path(store$backup$dir, DESTINATION_FILE))
  expect_maintenance_error("recipients_unapproved", back_up(store))
})

test_that("a backup goes only to the folder and the volume that were set up", {
  store <- filled_vault()
  dir <- store$backup$dir
  Sys.chmod(dir, "777", use_umask = FALSE)
  expect_maintenance_error("destination_unsafe", back_up(store))
  Sys.chmod(dir, "700")
  # A whole copy of the place on another volume.
  local({
    local_constant("destination_volume", function(...) "another")
    expect_maintenance_error("destination_missing", back_up(store))
  })
  # The folder is exchanged while the backup is being written.
  away <- paste0(dir, "-away")
  original <- encrypt_stream
  local({
    local_constant("encrypt_stream", function(...) {
      result <- original(...)
      if (!dir.exists(away)) {
        file.rename(dir, away)
        dir.create(dir, mode = "0700")
      }
      result
    })
    expect_error(back_up(store), class = "maintenance_error")
  })
  expect_length(list.files(dir), 0)
  expect_length(list.files(away, "^superset-backup.*age$"), 0)
  unlink(dir, recursive = TRUE)
  file.rename(away, dir)
  expect_true(back_up(store)$bytes > 0)
  expect_null(ledger_problem(store$con, dir))
})
