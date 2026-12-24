"""Relay one Xero OAuth callback from a fixed local port to a worktree's app."""

import argparse
import http.server
import sys
import time
import urllib.parse

CALLBACK_PATH = "/XeroOAuthCallback"
DEFAULT_LISTEN_PORT = 7999


class RelayServer(http.server.HTTPServer):
    allow_reuse_address = True
    timeout = 1.0
    app_port = 0
    relayed = False


class RelayHandler(http.server.BaseHTTPRequestHandler):
    server: RelayServer
    # A stalled client must not hold up the single-threaded relay.
    timeout = 10

    def do_GET(self) -> None:
        url = urllib.parse.urlsplit(self.path)
        parameters = urllib.parse.parse_qs(url.query)
        if url.path != CALLBACK_PATH or not {"code", "error"} & parameters.keys():
            self.send_error(404)
            return
        self.send_response(302)
        self.send_header(
            "Location",
            f"http://localhost:{self.server.app_port}{CALLBACK_PATH}?{url.query}",
        )
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", "0")
        self.end_headers()
        self.server.relayed = True

    def log_message(self, format: str, *args: object) -> None:
        """Stay silent: the callback URL carries an authorization code."""


def main() -> int:
    parser = argparse.ArgumentParser(prog="xero-connect", description=__doc__)
    parser.add_argument("app_port", type=int, help=argparse.SUPPRESS)
    parser.add_argument("--listen-port", type=int, default=DEFAULT_LISTEN_PORT)
    parser.add_argument("--minutes", type=float, default=60)
    options = parser.parse_args()
    try:
        server = RelayServer(("127.0.0.1", options.listen_port), RelayHandler)
    except OSError as error:
        print(
            f"xero-connect: cannot listen on port {options.listen_port}: {error.strerror}."
            " Another worktree may be connecting.",
            file=sys.stderr,
        )
        return 75
    server.app_port = options.app_port
    print(
        f"Waiting for Xero on http://localhost:{options.listen_port}{CALLBACK_PATH}.\n"
        f"Sign in at http://localhost:{options.app_port}/Xero and connect.",
        flush=True,
    )
    deadline = time.monotonic() + options.minutes * 60
    with server:
        while not server.relayed and time.monotonic() < deadline:
            server.handle_request()
    if not server.relayed:
        print("xero-connect: no callback arrived in time.", file=sys.stderr)
        return 1
    print("Passed the Xero callback to this worktree.")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
