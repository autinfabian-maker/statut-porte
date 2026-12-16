#!/usr/bin/env python3
"""Serveur local « Statut de porte » — pour un PC portable qui crée son propre Wi-Fi, sans internet.

- Sert l'application (index.html) à l'adresse http://10.42.0.1/
- Stocke les statuts et les bibliothèques (même format que Firebase) dans un fichier JSON
- Envoie les changements en temps réel aux iPad (flux « text/event-stream », comme Firebase)
- Page d'administration http://10.42.0.1/admin pour mettre à jour l'application sans clavier

Uniquement la bibliothèque standard de Python 3 : rien à installer.
"""
import argparse, json, os, queue, re, threading, time, hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit, unquote

TOPIC = 'sne-porte-xyy8laet63uoa1uxd6gf'
RE_OFFICE = re.compile(r'^[a-z0-9]{1,20}$')
RE_LIB = re.compile(r'^p[0-9a-z]{1,12}$')
MAX_BODY = 16 * 1024
MAX_INDEX = 4 * 1024 * 1024

lock = threading.RLock()
data = {}
subs = []           # [(chemin, file d'attente)]
ARGS = None


# ---------------------------------------------------------------- stockage
def load():
    global data
    try:
        with open(ARGS.data, encoding='utf-8') as f:
            data = json.load(f) or {}
    except FileNotFoundError:
        data = {}
    except Exception as e:  # fichier abîmé : on repart à vide mais on garde une copie
        os.replace(ARGS.data, ARGS.data + '.abime-' + time.strftime('%Y%m%d-%H%M%S'))
        print('Fichier de données illisible, copie conservée :', e, flush=True)
        data = {}


def save():
    tmp = ARGS.data + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(data, f, ensure_ascii=False)
        f.flush(); os.fsync(f.fileno())
    os.replace(tmp, ARGS.data)


def get_node(parts):
    o = data
    for p in parts:
        if not isinstance(o, dict) or p not in o:
            return None
        o = o[p]
    return o


def set_node(parts, value):
    o = data
    for p in parts[:-1]:
        if not isinstance(o.get(p), dict):
            o[p] = {}
        o = o[p]
    if value is None:
        o.pop(parts[-1], None)
        prune(parts[:-1])
    else:
        o[parts[-1]] = value


def prune(parts):  # supprime les dossiers devenus vides (comme Firebase)
    while parts:
        node = get_node(parts)
        if isinstance(node, dict) and not node:
            parent = get_node(parts[:-1]) if len(parts) > 1 else data
            parent.pop(parts[-1], None)
            parts = parts[:-1]
        else:
            break


# ---------------------------------------------------------------- règles (identiques à celles de Firebase)
def readable(parts):
    return len(parts) >= 1 and parts[0] == TOPIC


def writable(parts, value):
    p = parts
    if len(p) >= 4 and p[0] == TOPIC and p[1] == 'o' and RE_OFFICE.match(p[2]):
        rest = p[3:]
    elif len(p) >= 2 and p[0] == TOPIC:
        rest = p[1:]
    else:
        return False
    if rest == ['statut']:
        return value is None or (isinstance(value, dict) and isinstance(value.get('s'), str)
                                 and isinstance(value.get('at'), (int, float)) and not isinstance(value.get('at'), bool))
    if len(rest) == 2 and rest[0] == 'lib' and RE_LIB.match(rest[1]):
        return value is None or (isinstance(value, dict) and 'p' in value and 'at' in value)
    return False


def related(a, b):
    n = min(len(a), len(b))
    return a[:n] == b[:n]


def notify(parts):
    with lock:
        targets = [q for (sp, q) in subs if related(sp, parts)]
    for q in targets:
        try:
            q.put_nowait(1)
        except queue.Full:
            pass


# ---------------------------------------------------------------- page d'administration
ADMIN_PAGE = """<!DOCTYPE html><html lang="fr"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>Administration — Statut de porte</title>
<style>body{margin:0;font:17px/1.5 system-ui,-apple-system,sans-serif;background:#F2F4F7;color:#101828}
main{max-width:560px;margin:40px auto;padding:24px;background:#fff;border-radius:16px}
h1{margin:0 0 6px;font-size:26px}p{color:#475467}label{display:block;font-weight:600;margin:16px 0 6px}
input{width:100%;box-sizing:border-box;min-height:46px;font-size:17px;padding:8px 12px;border:2px solid #D0D5DD;border-radius:10px}
button{margin-top:20px;width:100%;min-height:52px;border:0;border-radius:12px;background:#101828;color:#fff;font-size:18px;font-weight:700}
#r{margin-top:16px;font-weight:600}.ok{color:#1E7A46}.ko{color:#B42318}code{background:#F2F4F7;padding:2px 6px;border-radius:6px}</style></head>
<body><main><h1>Mettre à jour l'application</h1>
<p>Version installée : <code id="v">…</code></p>
<p>Choisis le nouveau fichier <b>index.html</b> (le même que sur GitHub). Les iPad se mettront à jour seuls dans la demi-heure.</p>
<label for="f">Fichier index.html</label><input id="f" type="file" accept=".html,text/html">
<label for="pw">Mot de passe d'administration</label><input id="pw" type="password" autocomplete="current-password">
<button id="go">Mettre à jour</button><div id="r" role="status"></div></main>
<script>
fetch('/sante').then(r=>r.json()).then(j=>{document.getElementById('v').textContent=j.version||'?';});
document.getElementById('go').onclick=async()=>{
  const f=document.getElementById('f').files[0], r=document.getElementById('r');
  if(!f){r.className='ko';r.textContent='Choisis d\\'abord le fichier index.html.';return;}
  r.className='';r.textContent='Envoi…';
  const res=await fetch('/admin/index',{method:'POST',headers:{'X-Admin-Password':document.getElementById('pw').value},body:await f.text()});
  const j=await res.json().catch(()=>({}));
  r.className=res.ok?'ok':'ko';r.textContent=res.ok?('Mise à jour faite : version '+j.version):('Refusé : '+(j.erreur||res.status));
  if(res.ok)document.getElementById('v').textContent=j.version;
};
</script></body></html>"""


def index_version():
    try:
        with open(os.path.join(ARGS.root, 'index.html'), encoding='utf-8') as f:
            m = re.search(r"const VERSION = '([^']+)'", f.read())
            return m.group(1) if m else None
    except Exception:
        return None


# ---------------------------------------------------------------- HTTP
class Handler(BaseHTTPRequestHandler):
    server_version = 'StatutPorte/1.0'

    def log_message(self, fmt, *a):
        if ARGS.verbose:
            super().log_message(fmt, *a)

    def send_json(self, code, obj, extra=None):
        body = json.dumps(obj, ensure_ascii=False).encode('utf-8')
        self.send_response(code)
        self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def db_parts(self):
        path = urlsplit(self.path).path
        if not path.startswith('/db/') or not path.endswith('.json'):
            return None
        inner = unquote(path[4:-5]).strip('/')
        parts = [p for p in inner.split('/') if p]
        if any(p in ('.', '..') or not re.match(r'^[A-Za-z0-9_\-]{1,64}$', p) for p in parts):
            return None
        return parts

    def read_body(self, limit):
        n = int(self.headers.get('Content-Length') or 0)
        if n > limit:
            return None
        return self.rfile.read(n)

    # -------- lecture
    def do_GET(self):
        path = urlsplit(self.path).path
        if path in ('/', '/index.html'):
            return self.serve_index()
        if path == '/admin':
            body = ADMIN_PAGE.encode('utf-8')
            self.send_response(200)
            self.send_header('Content-Type', 'text/html; charset=utf-8')
            self.send_header('Content-Length', str(len(body)))
            self.send_header('Cache-Control', 'no-store')
            self.end_headers(); self.wfile.write(body); return
        if path == '/sante':
            with lock:
                n = len(subs)
            return self.send_json(200, {'ok': True, 'version': index_version(), 'flux_ouverts': n, 'heure': time.strftime('%Y-%m-%d %H:%M:%S')})
        parts = self.db_parts()
        if parts is None or not readable(parts):
            return self.send_json(403, {'error': 'Permission denied'})
        if 'text/event-stream' in (self.headers.get('Accept') or ''):
            return self.stream(parts)
        with lock:
            node = get_node(parts)
        return self.send_json(200, node)

    def serve_index(self):
        try:
            with open(os.path.join(ARGS.root, 'index.html'), 'rb') as f:
                body = f.read()
        except FileNotFoundError:
            return self.send_json(404, {'error': 'index.html introuvable'})
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-cache')
        self.end_headers()
        self.wfile.write(body)

    def stream(self, parts):
        q = queue.Queue(maxsize=50)
        with lock:
            subs.append((parts, q))
        try:
            self.send_response(200)
            self.send_header('Content-Type', 'text/event-stream')
            self.send_header('Cache-Control', 'no-cache')
            self.send_header('Connection', 'close')
            self.end_headers()

            def send_put():
                with lock:
                    node = get_node(parts)
                msg = 'event: put\ndata: ' + json.dumps({'path': '/', 'data': node}, ensure_ascii=False) + '\n\n'
                self.wfile.write(msg.encode('utf-8')); self.wfile.flush()

            send_put()
            while True:
                try:
                    q.get(timeout=25)
                    while not q.empty():      # regroupe les changements rapprochés
                        q.get_nowait()
                    send_put()
                except queue.Empty:
                    self.wfile.write(b'event: keep-alive\ndata: null\n\n'); self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass
        finally:
            with lock:
                subs[:] = [(sp, sq) for (sp, sq) in subs if sq is not q]

    # -------- écriture
    def do_PUT(self):
        parts = self.db_parts()
        raw = self.read_body(MAX_BODY)
        if parts is None or raw is None:
            return self.send_json(400, {'error': 'Requête invalide'})
        try:
            value = json.loads(raw.decode('utf-8'))
        except Exception:
            return self.send_json(400, {'error': 'JSON invalide'})
        if not writable(parts, value):
            return self.send_json(403, {'error': 'Permission denied'})
        with lock:
            set_node(parts, value)
            save()
        notify(parts)
        return self.send_json(200, value)

    def do_DELETE(self):
        parts = self.db_parts()
        if parts is None or not writable(parts, None):
            return self.send_json(403, {'error': 'Permission denied'})
        with lock:
            set_node(parts, None)
            save()
        notify(parts)
        return self.send_json(200, None)

    def do_POST(self):
        if urlsplit(self.path).path != '/admin/index':
            return self.send_json(404, {'erreur': 'introuvable'})
        try:
            with open(ARGS.admin_pass_file, encoding='utf-8') as f:
                expected = f.read().strip()
        except Exception:
            return self.send_json(500, {'erreur': 'mot de passe d\'administration non configuré'})
        given = self.headers.get('X-Admin-Password') or ''
        if not expected or not hmac.compare_digest(given.encode(), expected.encode()):
            time.sleep(1)
            return self.send_json(403, {'erreur': 'mot de passe incorrect'})
        raw = self.read_body(MAX_INDEX)
        if raw is None:
            return self.send_json(413, {'erreur': 'fichier trop gros'})
        text = raw.decode('utf-8', 'replace')
        m = re.search(r"const VERSION = '([^']+)'", text)
        if not text.lstrip().lower().startswith('<!doctype html') or not m or TOPIC not in text:
            return self.send_json(400, {'erreur': 'ce n\'est pas le fichier index.html de l\'application'})
        target = os.path.join(ARGS.root, 'index.html')
        if os.path.exists(target):
            os.replace(target, target + '.precedent')
        tmp = target + '.tmp'
        with open(tmp, 'wb') as f:
            f.write(raw)
        os.replace(tmp, target)
        return self.send_json(200, {'ok': True, 'version': m.group(1)})


def main():
    global ARGS
    ap = argparse.ArgumentParser()
    ap.add_argument('--port', type=int, default=80)
    ap.add_argument('--root', default=os.path.dirname(os.path.abspath(__file__)))
    ap.add_argument('--data', default='/var/lib/statut-porte/data.json')
    ap.add_argument('--admin-pass-file', default='/etc/statut-porte/admin.pass')
    ap.add_argument('--verbose', action='store_true')
    ARGS = ap.parse_args()
    os.makedirs(os.path.dirname(os.path.abspath(ARGS.data)), exist_ok=True)
    load()
    srv = ThreadingHTTPServer(('0.0.0.0', ARGS.port), Handler)
    srv.daemon_threads = True
    print(f'Statut de porte : http://0.0.0.0:{ARGS.port}/  (version {index_version()})', flush=True)
    srv.serve_forever()


if __name__ == '__main__':
    main()
