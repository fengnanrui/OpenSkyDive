"""Three loopback origins, one ephemeral demo account. No external requests."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread
import secrets
import sys
import time

account = secrets.token_urlsafe(24)
approved = False

class Demo(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def html(self, text):
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Cache-Control','no-store')
        self.end_headers()
        self.wfile.write(('<!doctype html><meta charset=utf-8><style>body{font:18px system-ui}button,summary,select{font:inherit;padding:6px}</style>'+text).encode())

    def redirect(self, url, login=False):
        self.send_response(303)
        if login:
            self.send_header('Set-Cookie', 'demo='+account+'; HttpOnly; SameSite=Lax; Path=/')
        self.send_header('Location', url)
        self.end_headers()

    def do_POST(self):
        global approved
        if self.server == identity and self.path == '/approve':
            approved = True
            self.redirect(home+'/return')
        else:
            self.send_error(404)

    def do_GET(self):
        global approved
        if self.server == identity:
            self.html('<h2>Demo identity</h2><form method=post action=/approve><button id=demo>Sign in as demo</button></form>')
        elif self.server == reports:
            self.html("""<details><summary>Inventory</summary>
              <label>Region<select><option>All</option><option>North</option><option>South</option></select></label>
              <output>Report waiting</output></details>
              <script>document.querySelector('select').onchange=e=>{
              const text = e.target.value==='North' ? 'North stock 81':'South stock 45';
              document.querySelector('output').textContent=text;
              parent.postMessage(text,'""" + home + """');
              }</script>""")
        elif self.path == '/return' and approved:
            approved = False
            self.redirect(home+'/',login=True)
        elif self.path == '/slow' and self.headers.get('Cookie','') == 'demo='+account:
            time.sleep(3.2)
            self.html('<h2>Updated report</h2>')
        elif self.headers.get('Cookie','') == 'demo='+account:
            self.html(f"""<h2>Welcome Demo</h2><iframe width=600 height=290 src="{embed}/panel"></iframe>
              <output>Not ready</output><script>
              onmessage=e=>{{if(e.origin==='{embed}')document.querySelector('output').textContent=e.data}};
              </script>""")
        elif self.path == '/start':
            self.redirect(auth+'/')
        else:
            self.html('<h1>Sign in</h1><input autocomplete=username placeholder="Account"><input type=password><a href=/start>Use demo account</a>')

servers = [ThreadingHTTPServer(('127.0.0.1',0),Demo) for _ in range(3)]
portal,identity,reports = servers
home = 'http://127.0.0.1:%d'%portal.server_port
auth = 'http://localhost:%d'%identity.server_port
embed = 'http://localhost:%d'%reports.server_port
for server in servers:
    Thread(target=server.serve_forever,daemon=True).start()
Path(sys.argv[1]).write_text('\n'.join((home,auth,embed)))
while True: time.sleep(300)
