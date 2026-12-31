import json, os, socket, subprocess, sys, time, hashlib, urllib.request as U, urllib.error
O = U.build_opener(U.ProxyHandler({}))
def req(url, data=None, tok=None, raw=None, t=60):
    b = raw if raw is not None else (json.dumps(data).encode() if data is not None else None)
    try:
        r = O.open(U.Request(url, data=b, headers={'X-Token': tok} if tok else {}), timeout=t); return r.status, r.read()
    except urllib.error.HTTPError as e: return e.code, e.read()
def js(r): return json.loads(r[1])
def identity(d, who):
    os.makedirs(d, exist_ok=True); open(d + '/identity.key', 'wb').write(hashlib.sha256(f"axis-ci-{who}-{os.environ['GITHUB_RUN_ID']}-{os.environ['GITHUB_RUN_ATTEMPT']}".encode()).digest())
def run(exe, d, **k):
    p = subprocess.Popen([exe, '--headless'], env=dict(os.environ, AXIS_DATA=d, **k))
    for _ in range(100):
        time.sleep(.3)
        try: j = json.load(open(d + '/app.json')); O.open(j['url'], timeout=2); return p, j
        except Exception: pass
    sys.exit('program nenabehl')
fails = []
def ck(n, c, i=''):
    print('OK  ' if c else 'FAIL', n, '' if c else i, flush=True); c or fails.append(n)
