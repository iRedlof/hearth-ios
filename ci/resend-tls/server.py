"""Counts the copies of a command that reach a server, over plain HTTP/1.1, TLS HTTP/1.1 and TLS HTTP/2.
Loopback only. POST /new?proto=&case=&reset= gives a fresh port (its own connection pool); GET /counts?port=.
processed: read whole and acted on. refused: the server said, by protocol, that it did NOT act on it.
unread: there when the connection closed, never read. Only a second PROCESSED copy is a double command."""
import json, select, socket, ssl, struct, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse
import h2.config, h2.connection, h2.errors, h2.events

CERT, KEY = sys.argv[1], sys.argv[2]
def context(proto):
    c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.minimum_version = ssl.TLSVersion.TLSv1_2
    c.load_cert_chain(CERT, KEY); c.set_alpn_protocols(["h2"] if proto == "h2" else ["http/1.1"]); return c

class Target:
    def __init__(self, proto, case, reset):
        self.proto, self.case, self.reset = proto, case, reset
        self.lock = threading.Lock(); self.spent = False; self.conns = 0
        self.processed, self.refused, self.unread, self.preflight, self.errors = [], [], [], [], []
        self.closed = threading.Event()
        self.s = socket.create_server(("127.0.0.1", 0), backlog=32); self.port = self.s.getsockname()[1]
        self.ctx = None if proto == "http" else context(proto)
        threading.Thread(target=self.accept, daemon=True).start()
    def accept(self):
        while True:
            try: c, _ = self.s.accept()
            except OSError: return
            with self.lock: self.conns += 1; i = self.conns
            threading.Thread(target=self.serve, args=(c, i), daemon=True).start()
    def serve(self, raw, i):
        c = raw
        try:
            raw.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            if self.ctx: c = self.ctx.wrap_socket(raw, server_side=True)
            (self.h2 if self.proto == "h2" else self.h1)(c, i)
        except (OSError, ssl.SSLError) as e:
            with self.lock: self.errors.append(type(e).__name__)
        finally: self.end(c, False)
    def end(self, c, reset):
        try:
            if reset: c.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
            c.close()
        except OSError: pass
    def first(self):
        with self.lock:
            if self.spent: return False
            self.spent = True; return True
    def h1(self, c, i):
        data, served = b"", 0
        while True:
            if self.case == "closedAsItArrives" and served and not self.spent:
                select.select([c], [], [], 10)
                if self.first():
                    with self.lock: self.unread.append(i)
                    return self.end(c, self.reset)
            while b"\r\n\r\n" not in data:
                b = c.recv(65536)
                if not b: return
                data += b
            head, data = data.split(b"\r\n\r\n", 1); lines = head.decode().split("\r\n")
            n = next((int(l.split(":")[1]) for l in lines if l.lower().startswith("content-length:")), 0)
            while len(data) < n:
                b = c.recv(65536)
                if not b: return
                data += b
            data = data[n:]; served += 1; command = lines[0].split(" ")[1] == "/command"
            with self.lock: (self.processed if command else self.preflight).append(i)
            if command and self.case in ("newAfterRead", "reusedAfterRead") and self.first(): return self.end(c, self.reset)
            c.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: keep-alive\r\n\r\n{}")
            if not command and self.case == "closedBeforeReuse":
                time.sleep(.02); self.end(c, self.reset); self.closed.set(); return
    def h2(self, c, i):
        k = h2.connection.H2Connection(h2.config.H2Configuration(client_side=False)); k.initiate_connection(); c.sendall(k.data_to_send())
        paths, last = {}, 0
        while True:
            b = c.recv(65536)
            if not b: return
            for e in k.receive_data(b):
                if isinstance(e, h2.events.RequestReceived):
                    paths[e.stream_id] = dict((x if isinstance(x, str) else x.decode(), y if isinstance(y, str) else y.decode()) for x, y in e.headers)[":path"]
                elif isinstance(e, h2.events.DataReceived): k.acknowledge_received_data(e.flow_controlled_length, e.stream_id)
                elif isinstance(e, h2.events.StreamEnded):
                    sid, command = e.stream_id, paths[e.stream_id] == "/command"
                    case = self.case if command and self.case not in ("none", "goawayBeforeReuse", "closedBeforeReuse") and self.first() else None
                    if case in ("goawayUnprocessed", "refusedStream"):
                        with self.lock: self.refused.append(i)
                        if case == "refusedStream": k.reset_stream(sid, h2.errors.ErrorCodes.REFUSED_STREAM); c.sendall(k.data_to_send()); continue
                        k.close_connection(last_stream_id=last); c.sendall(k.data_to_send()); time.sleep(.05); return self.end(c, False)
                    with self.lock: (self.processed if command else self.preflight).append(i)
                    if case in ("newAfterRead", "reusedAfterRead"): return self.end(c, self.reset)
                    if case == "goawayProcessed": k.close_connection(last_stream_id=sid); c.sendall(k.data_to_send()); time.sleep(.05); return self.end(c, False)
                    if case == "resetProcessed": k.reset_stream(sid, h2.errors.ErrorCodes.INTERNAL_ERROR); c.sendall(k.data_to_send()); continue
                    last = sid
                    k.send_headers(sid, [(":status", "200"), ("content-type", "application/json"), ("content-length", "2")]); k.send_data(sid, b"{}", end_stream=True)
                    c.sendall(k.data_to_send())
                    if not command and self.case in ("goawayBeforeReuse", "closedBeforeReuse"):
                        time.sleep(.02)
                        if self.case == "goawayBeforeReuse":
                            k.close_connection(last_stream_id=sid); c.sendall(k.data_to_send()); self.closed.set()
                            # A stream sent before the client saw the GOAWAY: beyond last_stream_id, so not acted on.
                            c.settimeout(3)
                            try:
                                rest = b""
                                while True:
                                    x = c.recv(65536)
                                    if not x: return
                                    rest += x
                                    while len(rest) >= 9 and len(rest) >= 9 + int.from_bytes(rest[:3], "big"):
                                        size, kind = int.from_bytes(rest[:3], "big"), rest[3]
                                        if kind == 1:
                                            with self.lock: self.refused.append(i)
                                        rest = rest[9 + size:]
                            except socket.timeout: return
                        self.end(c, self.reset); self.closed.set(); return
            out = k.data_to_send()
            if out: c.sendall(out)

targets = {}
class Control(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def reply(self, v):
        b = json.dumps(v).encode(); self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        u = urlparse(self.path); q = {a: b[0] for a, b in parse_qs(u.query).items()}
        if u.path == "/new":
            t = Target(q["proto"], q["case"], q["reset"] == "1"); targets[t.port] = t; return self.reply({"port": t.port})
        t = targets[int(q["port"])]
        if u.path == "/wait": t.closed.wait(5); return self.reply({"ok": t.closed.is_set()})
        with t.lock: r = {k: list(getattr(t, k)) for k in ("processed", "refused", "unread", "preflight", "errors")}
        if q.get("end"): t.s.close()
        self.reply(r)
class Server(ThreadingHTTPServer): request_queue_size = 256; daemon_threads = True
s = Server(("127.0.0.1", 18443), Control); s.socket = context("http/1.1").wrap_socket(s.socket, server_side=True)
print("ready", flush=True); s.serve_forever()
