from lib import *
exe='target/release/axis-host'; d='/tmp/h'; identity(d,'host'); os.makedirs(d+'/server-data/resources/[axis]',exist_ok=True); open(d+'/installed.txt','w').write('1'); open(d+'/server-data/license.cfg','w').write('x')
p,j=run(exe,d); B,T=j['url'],j['token']; req(B+'hub/host',{},T); t0=time.time()
while time.time()-t0<900 and not os.path.exists(d+'/server-data/resources/[axis]/done.txt'):
    for r in js(req(B+'api/state?since=0',tok=T))['requests']: req(B+'api/requests',{'match':r['match'],'allow':True},T)
    time.sleep(1)
