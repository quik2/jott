"""A stand-in for api.github.com, github.com and Hugging Face in `make updater-test`.

Serves files from --root on 127.0.0.1 (a free port, written to --port-file),
using Python's http.server. Logs every request's method, path and headers as
one JSON line in --log, so the test can check what the helper sends. A file
named <path>.redirect makes <path> answer 302 to the URL inside it.

Under /hf/ (the model files) it also answers `Range: bytes=<start>-` with 206
and a Content-Range, as Hugging Face's storage does, and three more marker
files change how <path> is served:
  <path>.norange   ignore Range and send the whole file with 200;
  <path>.truncate  send only the number of bytes inside it, then close the
                   connection (a dropped download);
  <path>.slow      sleep the number of seconds inside it after every 64 KiB.
"""
import argparse
import functools
import http.server
import json
import os
import re
import time


class Handler(http.server.SimpleHTTPRequestHandler):
    log_path = None

    def log_message(self, *args):
        pass

    def record(self):
        with open(self.log_path, "a") as log:
            log.write(json.dumps({"method": self.command, "path": self.path,
                                  "headers": [[k, v] for k, v in self.headers.items()]}) + "\n")

    def do_GET(self):
        self.record()
        target = self.translate_path(self.path)
        if os.path.isfile(target + ".redirect"):
            with open(target + ".redirect") as f:
                location = f.read().strip()
            self.send_response(302)
            self.send_header("Location", location)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if self.path.startswith("/hf/") and os.path.isfile(target):
            self.send_model_file(target)
            return
        super().do_GET()

    def send_model_file(self, target):
        def marker(name):
            path = target + "." + name
            if not os.path.isfile(path):
                return None
            with open(path) as f:
                return f.read().strip()

        size = os.path.getsize(target)
        start = 0
        asked = self.headers.get("Range")
        if asked and marker("norange") is None:
            match = re.fullmatch(r"bytes=(\d+)-", asked)
            if not match or int(match.group(1)) >= size:
                self.send_response(416)
                self.send_header("Content-Range", "bytes */%d" % size)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            start = int(match.group(1))
            self.send_response(206)
            self.send_header("Content-Range", "bytes %d-%d/%d" % (start, size - 1, size))
        else:
            self.send_response(200)
        length = size - start
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(length))
        self.end_headers()
        truncate = marker("truncate")
        limit = min(length, int(truncate)) if truncate is not None else length
        delay = float(marker("slow") or 0)
        with open(target, "rb") as f:
            f.seek(start)
            sent = 0
            while sent < limit:
                chunk = f.read(min(65536, limit - sent))
                if not chunk:
                    break
                try:
                    self.wfile.write(chunk)
                    self.wfile.flush()
                except (BrokenPipeError, ConnectionResetError):
                    # The helper hung up (a cancelled or refused download).
                    self.close_connection = True
                    return
                sent += len(chunk)
                if delay:
                    time.sleep(delay)
        if truncate is not None:
            self.close_connection = True

    def do_HEAD(self):
        self.record()
        self.send_error(405)

    def do_POST(self):
        self.record()
        self.send_error(405)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True)
    parser.add_argument("--port-file", required=True)
    parser.add_argument("--log", required=True)
    args = parser.parse_args()
    Handler.log_path = args.log
    handler = functools.partial(Handler, directory=args.root)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    with open(args.port_file + ".tmp", "w") as f:
        f.write(str(server.server_address[1]))
    os.rename(args.port_file + ".tmp", args.port_file)
    server.serve_forever()


if __name__ == "__main__":
    main()
