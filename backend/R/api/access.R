# Who may talk to the API: only pages and programs on this computer that use its own address.
# A web page elsewhere can point its name at 127.0.0.1 and have a browser send requests here. The
# Host header then still has that name, so it is refused, before anything is read.
#
# This does not identify people or programs: everything that runs on this computer can send such a
# request. R/api/session.R decides who may read more than whether the application works.

LOCAL_NAMES <- c("127.0.0.1", "localhost", "[::1]")

# The API's own port, and that of the local pages, whose server passes requests on.
allowed_hosts <- function(ports = c(8000L, 5173L)) {
  as.vector(outer(LOCAL_NAMES, ports, paste, sep = ":"))
}

# Headers that claim another host or sender, such as X-Forwarded-Host, are not looked at.
# The owner's page is a file, so a browser says that its form comes from nowhere. It is useful only
# with the key in it, and for that one address the sender does not matter.
request_allowed <- function(req, hosts) {
  one <- function(value) is.character(value) && length(value) == 1 && !is.na(value)
  origin <- req$HTTP_ORIGIN
  site <- req$HTTP_SEC_FETCH_SITE
  # Two Host headers arrive as one text with a comma, which is in no list.
  if (!one(req$HTTP_HOST) || !tolower(req$HTTP_HOST) %in% hosts) {
    return(FALSE)
  }
  if (identical(req$REQUEST_METHOD, "POST") && identical(req$PATH_INFO, "/api/v1/session")) {
    return(TRUE)
  }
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
