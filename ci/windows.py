# opravdova instalace na Windows + hostitel pro test pres internet
from lib import *
import threading, http.server, glob
exe, d = os.path.abspath('target/release/axis-host.exe'), os.path.abspath('data')
identity(d, 'host')
p, j = run(exe, d); B, T = j['url'], j['token']
req(B + 'hub/host', {}, T); t0 = time.time(); last = ''
while time.time() - t0 < 900:
    s = js(req(B + 'hub/state', tok=T)); x = s['setup']
    if x['step'] != last: last = x['step']; print(f"{time.time()-t0:5.0f}s {x['pct']:3}% {last}", flush=True)
    if s['installed'] or x['error']: break
    time.sleep(1)
ck(f'instalace od nuly ({time.time()-t0:.0f}s)', s['installed'], x['error'])
ck('klic jeste chybi', not s['ready']); ck('bez klice nestartuje', req(B + 'api/power', {'action': 'start'}, T)[0] == 400)
ck('databaze', 'tables' in js(req(B + 'api/db', tok=T)))
req(B + 'api/db/sql', {'sql': "CREATE TABLE t (id INT PRIMARY KEY, n VARCHAR(20)); INSERT INTO t VALUES (1,'Příliš')"}, T)
r = js(req(B + 'api/db/table?t=t', tok=T)); ck('databaze cestina', r.get('rows') == [['1', 'Příliš']], r)
l = js(req(B + 'api/resources', tok=T))['list']; print([(x['cat'], x['name']) for x in l]); ck('resources', {'oxmysql', 'bob74_ipl', 'axis_queue', 'tx', 'axis_spawn'} <= {x['name'] for x in l})
ck('klic', req(B + 'hub/key', {'key': 'cfxk_ciTestKeyNotReal_123456'}, T)[0] == 200)
r = req(B + 'api/power', {'action': 'start'}, T); print(r)
time.sleep(45); s = js(req(B + 'api/state?since=0', tok=T)); print('\n'.join(x['t'] for x in s['log'])[-5000:]); print('stav', s['state'], 'ram', s['ram'], 'db', s['dbRam'])
print('chyby', js(req(B + 'api/errors', tok=T))); ck('FXServer se spustil a pise do konzole', any('panel' not in x['t'] for x in s['log'])); ck('klic neni v konzoli', 'ciTestKey' not in json.dumps(s))
ck('spatny klic se zahodi', not js(req(B + 'hub/state', tok=T))['hasKey'])
req(B + 'api/power', {'action': 'stop'}, T)
for _ in range(40):
    if js(req(B + 'api/state?since=0', tok=T))['state'] == 'off': break
    time.sleep(.5)
ck('vypnuti', js(req(B + 'api/state?since=0', tok=T))['state'] == 'off')
# nahrada za hru, at jde zmerit tunel
class S(http.server.BaseHTTPRequestHandler):
    def do_GET(s): b = b'x' * 2000000 if s.path == '/big' else s.client_address[0].encode(); s.send_response(200); s.send_header('Content-Length', str(len(b))); s.end_headers(); s.wfile.write(b)
    def log_message(*a): pass
h = http.server.ThreadingHTTPServer(('0.0.0.0', 30120), S); threading.Thread(target=h.serve_forever, daemon=True).start()
u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); u.bind(('0.0.0.0', 30120))
def udp():
    while True:
        try: x, a = u.recvfrom(65535); u.sendto(x, a)
        except OSError: pass
threading.Thread(target=udp, daemon=True).start()
done = d + '/server-data/resources/[axis]/ci/done.txt'
print('cekam na druhy pocitac', flush=True); t0 = time.time()
while time.time() - t0 < 900 and not os.path.exists(done):
    for r in js(req(B + 'api/state?since=0', tok=T))['requests']: print('povoluju', r, req(B + 'api/requests', {'match': r['match'], 'allow': True}, T), flush=True)
    time.sleep(1)
ck('druhy pocitac dobehl', os.path.exists(done))
time.sleep(3); req(B + 'hub/quit', {}, T)
try: p.wait(60)
except Exception: pass
ck('cisty konec', p.poll() == 0); o = subprocess.run('tasklist', capture_output=True, text=True).stdout.lower(); ck('nic nezustalo viset', 'mariadbd' not in o and 'fxserver' not in o)
print('FAILS', fails); sys.exit(bool(fails))
