"""Loopback-only transport fixture. No request data is stored."""
from http.server import BaseHTTPRequestHandler,HTTPServer
from pathlib import Path
import json

class Endpoint(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert body['messages'][1]['role']=='user'
        self.send_response(302 if self.path == '/redirect' else 200)
        if self.path == '/redirect':
            self.send_header('Location', '/valid')
        self.end_headers()
        if self.path == '/large':
            self.wfile.write(b'x' * 140000)
        else:
            self.wfile.write(json.dumps({'choices':[{'message':{'content':'{"operation":"blocked","summary":"No editable target"}'}}]}).encode())
server=HTTPServer(('127.0.0.1',0),Endpoint)
Path('.build/check/port').write_text(str(server.server_port))
server.serve_forever()
