# Two clocks. The wall clock gives dates and can be changed at any time. The uptime of the
# computer only runs forward, also while it sleeps, and is used for everything that is measured.

# Tests replace all five. R asks the system for `boot` when it is needed for the first time, so
# not to show the status.
sync_clock <- function(boot = computer_boot()) {
  list(
    now = function() as.numeric(Sys.time()), uptime = computer_uptime,
    boot = function() boot, sleep = Sys.sleep, random = function() stats::runif(1)
  )
}

# A random text that the system makes at every start. It says whether the computer was started
# again, and nothing about which computer it is.
computer_boot <- function() {
  linux <- "/proc/sys/kernel/random/boot_id"
  if (file.exists(linux)) {
    return(readLines(linux, n = 1))
  }
  trimws(processx::run("/usr/sbin/sysctl", c("-n", "kern.bootsessionuuid"), timeout = 5)$stdout)
}

# Seconds since the computer started. R's own proc.time() follows the wall clock.
computer_uptime <- function() {
  if (file.exists("/proc/uptime")) {
    return(as.numeric(sub(" .*", "", readLines("/proc/uptime", n = 1))))
  }
  # On macOS the system moves this time when the clock is set, so the difference stays right.
  text <- processx::run("/usr/sbin/sysctl", c("-n", "kern.boottime"), timeout = 5)$stdout
  parts <- regmatches(text, regexec("sec = ([0-9]+), usec = ([0-9]+)", text))[[1]]
  if (length(parts) != 3) stop("The uptime of the computer could not be read")
  as.numeric(Sys.time()) - as.numeric(parts[2]) - as.numeric(parts[3]) / 1e6
}

utc_text <- function(seconds) {
  format(as.POSIXct(seconds, origin = "1970-01-01", tz = "UTC"), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
}

# The date on this computer, which is the last day that is asked for.
local_day <- function(clock) format(as.POSIXct(clock$now(), origin = "1970-01-01"), "%Y-%m-%d")

add_days <- function(date, days) format(as.Date(date) + days)

# A smaller difference than this is ordinary adjustment.
CLOCK_TOLERANCE_SECONDS <- 5

# Call inside a transaction, before any decision that depends on the time. If the wall clock was
# changed since the last reading, every stored time moves with it. What is left of a budget
# window, a cooldown and a lease then stays as long as it really is. After a restart of the
# computer a change cannot be told from time that has passed. Then only what is impossible is
# corrected: a time in the future becomes now.
correct_clock <- function(con, clock, lease_seconds) {
  now <- clock$now()
  uptime <- clock$uptime()
  last <- db_query(con, "SELECT * FROM sync_coordinator")
  if (identical(last$clock_boot, clock$boot())) {
    jump <- (now - last$clock_wall) - (uptime - last$clock_uptime)
    if (abs(jump) > CLOCK_TOLERANCE_SECONDS) {
      db_execute(con, "UPDATE sync_requests SET counted_at = counted_at + ?", jump)
      db_execute(
        con, "UPDATE sync_coordinator SET expires_at = expires_at + ?,
                cooldown_set_at = cooldown_set_at + ?, cooldown_until = cooldown_until + ?",
        jump, jump, jump
      )
      db_execute(
        con, "UPDATE meta_stage_authorizations
              SET began_at = began_at + ?, expires_at = expires_at + ? WHERE ended_at IS NULL",
        jump, jump
      )
    }
  }
  db_execute(con, "UPDATE sync_requests SET counted_at = ? WHERE counted_at > ?", now, now)
  db_execute(
    con, "UPDATE sync_coordinator SET cooldown_until = cooldown_until - cooldown_set_at + ?,
            cooldown_set_at = ? WHERE cooldown_set_at > ?", now, now, now
  )
  db_execute(
    con, "UPDATE sync_coordinator SET clock_wall = ?, clock_uptime = ?, clock_boot = ?,
            expires_at = min(expires_at, ?)", now, uptime, clock$boot(), now + lease_seconds
  )
  now
}
