// okno bez horni listy: posouvani a zmena velikosti
(() => {
  const E = 6, post = m => window.ipc.postMessage(m);
  const edge = e => (e.clientY < E ? 'n' : e.clientY > innerHeight - E ? 's' : '') + (e.clientX < E ? 'w' : e.clientX > innerWidth - E ? 'e' : '');
  addEventListener('mousemove', e => { const d = edge(e); document.documentElement.style.cursor = d ? d + '-resize' : ''; });
  addEventListener('mousedown', e => {
    if (e.button !== 0) return;
    const d = edge(e);
    if (d) { e.preventDefault(); e.stopPropagation(); return post('size:' + d); }
    if (e.clientY < 62 && !e.target.closest('button,input,textarea,select,a,form,dialog,.card,[data-nodrag]')) post(e.detail === 2 ? 'max' : 'drag');
  }, true);
  // F5 a prave tlacitko nejsou web
  addEventListener('contextmenu', e => { if (!e.target.closest('input,textarea')) e.preventDefault(); });
})();
