import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

DATA = open(os.environ['SERVE_FILE'], 'rb').read()
PORT_FILE = os.environ['PORT_FILE']
MODE = os.environ.get('RANGE_MODE', 'range')


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def do_GET(self):
        rng = self.headers.get('Range', '')
        if MODE == 'range' and rng.startswith('bytes='):
            spec = rng[len('bytes='):]
            if ',' in spec:
                self.send_error(416, 'multipart ranges not supported')
                return
            start_s, _, end_s = spec.partition('-')
            try:
                start = int(start_s) if start_s else 0
                end = int(end_s) if end_s else len(DATA) - 1
            except ValueError:
                self.send_error(416, 'bad range')
                return
            if start < 0 or start >= len(DATA) or end < start:
                self.send_error(416, 'bad range')
                return
            end = min(end, len(DATA) - 1)
            body = DATA[start:end + 1]
            self.send_response(206)
            self.send_header('Accept-Ranges', 'bytes')
            self.send_header('Content-Range', f'bytes {start}-{end}/{len(DATA)}')
            self.send_header('Content-Length', str(len(body)))
            self.send_header('Connection', 'close')
            self.end_headers()
            self.wfile.write(body)
            return
        self.send_response(200)
        self.send_header('Accept-Ranges', 'bytes' if MODE == 'range' else 'none')
        self.send_header('Content-Length', str(len(DATA)))
        self.send_header('Connection', 'close')
        self.end_headers()
        self.wfile.write(DATA)

    def log_message(self, *_args):
        pass


server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
with open(PORT_FILE, 'w') as f:
    f.write(str(server.server_address[1]))
server.serve_forever()
