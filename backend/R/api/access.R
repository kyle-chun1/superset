# Who may talk to the API: only pages and programs on this computer that use its own address.
# A web page elsewhere can point its name at 127.0.0.1 and have a browser send requests here. The
# Host header then still has that name, so it is refused, before anything is read.
#
# This does not identify people or programs. Everything that runs on this computer can send a
# correct request.

LOCAL_NAMES <- c("127.0.0.1", "localhost", "[::1]")

# The API's own port, and that of the local pages, whose server passes requests on.
allowed_hosts <- function(ports = c(8000L, 5173L)) {
  as.vector(outer(LOCAL_NAMES, ports, paste, sep = ":"))
}

# Headers that claim another host or sender, such as X-Forwarded-Host, are not looked at.
request_allowed <- function(req, hosts) {
  one <- function(value) is.character(value) && length(value) == 1 && !is.na(value)
  origin <- req$HTTP_ORIGIN
  site <- req$HTTP_SEC_FETCH_SITE
  # Two Host headers arrive as one text with a comma, which is in no list.
  one(req$HTTP_HOST) && tolower(req$HTTP_HOST) %in% hosts &&
    # Browsers leave Origin out when a page reads from its own server, and so do other programs.
    # "null" is a page without an origin, which none of ours is.
    (is.null(origin) || one(origin) && origin %in% paste0("http://", hosts)) &&
    # What the browser itself says about where a request comes from.
    (is.null(site) || one(site) && site %in% c("same-origin", "none"))
}

# There is no Access-Control header in any answer, so no other origin can read one.
access_filter <- function(hosts) {
  function(req, res) {
    if (request_allowed(req, hosts)) {
      return(plumber::forward())
    }
    res$status <- 403L
    error_body("forbidden", "Requests are only accepted from this computer's own pages.")
  }
}
