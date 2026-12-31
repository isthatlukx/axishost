# druhy pocitac: pripoji se pres internet jen podle kodu
from lib import *
import re
exe = os.path.abspath('target/release/axis-host')
identity('/tmp/h', 'host'); q, j = run(exe, '/tmp/h'); code = j['code']; q.kill(); q.wait()
identity('/tmp/c', 'client'); p, j = run(exe, '/tmp/c'); B, T = j['url'], j['token']
blok = 'blok' in sys.argv; t0 = time.time(); r = {}
while time.time() - t0 < 1200:
    r = js(req(B + 'hub/connect', {'code': code, 'name': 'Kamos CI'}, T, t=200))
    if 'url' in r: break
    time.sleep(5)
ck('spojeno jen kodem', 'url' in r, r)
if 'url' not in r: sys.exit(1)
if blok:
    s = js(req(B + 'hub/state', tok=T)); ck(f"bez verejnych serveru ({time.time()-t0:.0f}s od zacatku, cesta {s['link']})", req(r['url'] + 'auth/name')[0] == 200, s); print(s['link']); req(B + 'hub/quit', {}, T); p.wait(30); sys.exit(bool(fails))
R, G = r['url'], r['gamePort']; print(r, 'cesta:', js(req(B + 'hub/state', tok=T))['link'])
print(req(R + 'auth/request', {'name': 'Kamos CI'}))
for _ in range(500):
    if js(req(R + 'auth/poll', {}))['state'] == 'ok': break
    time.sleep(1)
m = re.search(rb"TOKEN = '(\w+)'", req(R)[1]); ck('panel kamose', m); K = m.group(1).decode()
data = os.urandom(20_000_000); t0 = time.time(); s = req(R + 'api/upload?p=ci%2Fvelky.bin', raw=data, tok=K, t=300); dt = time.time() - t0; ck(f'20 MB ({20/dt:.1f} MB/s)', s[0] == 200, s)
from concurrent.futures import ThreadPoolExecutor
t0 = time.time()
with ThreadPoolExecutor(6) as ex: rs = list(ex.map(lambda i: req(R + f'api/upload?p=ci%2Fs%2Ff{i}.lua', raw=b'-- %d' % i, tok=K)[0], range(200)))
ck(f'200 malych souboru ({time.time()-t0:.1f}s)', rs == [200] * 200)
# hostitel zapne nahradu hry az po instalaci
for _ in range(60):
    try: ip = O.open(f'http://127.0.0.1:{G}/ip', timeout=10).read().decode(); break
    except Exception: time.sleep(2)
ck('hra TCP', ip.startswith('127.77.'), ip); ck('hra TCP velky soubor', len(O.open(f'http://127.0.0.1:{G}/big', timeout=60).read()) == 2000000)
u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); u.settimeout(2); L = []; n = 0
for size in [60, 500, 1200, 1392, 3000] * 40:
    d = os.urandom(size); t = time.time(); u.sendto(d, ('127.0.0.1', G))
    try:
        while u.recv(65535) != d: pass
        n += 1; L.append(time.time() - t)
    except socket.timeout: pass
ck(f'hra UDP {n}/200, odezva {sorted(L)[len(L)//2]*1000:.0f} ms' if L else 'hra UDP', n >= 194, n)
print('cesta:', js(req(B + 'hub/state', tok=T))['link'])
req(R + 'api/upload?p=ci%2Fdone.txt', raw=b'ok', tok=K); p.kill(); print('FAILS', fails); sys.exit(bool(fails))
