# Serves this folder on :8796 and appends each page's /report to reports.jsonl.
#   python3 serve.py   then   wiki.html, github.html, long.html (made by make.sh)
import http.server, json, os, sys
os.chdir(os.path.dirname(os.path.abspath(__file__)))
class H(http.server.SimpleHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers['Content-Length']))
        with open('reports.jsonl', 'a') as f: f.write(body.decode() + '\n')
        self.send_response(204); self.end_headers()
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(('127.0.0.1', 8796), H).serve_forever()
