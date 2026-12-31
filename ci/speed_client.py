from lib import *
import re, threading
exe='target/release/axis-host'; identity('/tmp/x','host'); q,j=run(exe,'/tmp/x'); code=j['code']; q.kill(); q.wait(); identity('/tmp/c','client'); p,j=run(exe,'/tmp/c'); B,T=j['url'],j['token']
for _ in range(100):
    t=time.time(); r=js(req(B+'hub/connect',{'code':code,'name':'CI'},T,t=200))
    if 'url' in r: break
    time.sleep(5)
print('pripojeno za %.0f s'%(time.time()-t),js(req(B+'hub/state',tok=T))['link']); R=r['url']; req(R+'auth/request',{'name':'CI'})
while js(req(R+'auth/poll',{}))['state']!='ok': time.sleep(1)
K=re.search(rb"TOKEN = '(\w+)'",req(R)[1]).group(1).decode()
for n in [10_000,100_000,500_000,1_000_000,3_000_000,10_000_000]:
    t=time.time()
    try: s=req(R+'api/upload?p=f.bin',raw=os.urandom(n),tok=K,t=90)[0]
    except Exception as e: s=repr(e)
    t1=time.time()
    try: g=len(req(R+'api/raw?p=f.bin',tok=K,t=90)[1])
    except Exception as e: g=repr(e)
    print(n,s,f'nahoru {n/(t1-t)/1e3:.0f} kB/s, dolu {n/(time.time()-t1)/1e3:.0f} kB/s',g,js(req(B+'hub/state',tok=T))['link'],flush=True)
    if s!=200: break
req(R+'api/upload?p=done.txt',raw=b'x',tok=K,t=60)
print('konec', js(req(B+'hub/state',tok=T))['link'])
