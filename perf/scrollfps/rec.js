// Frame recorder: every requestAnimationFrame while the page scrolls, from the
// first scroll event to 0.4 s after the last; posted to the server's /report.
(() => {
  let t = [], y = [], on = false, last = 0, long = 0;
  try { new PerformanceObserver(l => { long += l.getEntries().length; }).observe({ type: 'longtask', buffered: false }); } catch (e) {}
  function frame(ts) {
    t.push(ts); y.push(scrollY);
    if (performance.now() - last < 400) return requestAnimationFrame(frame);
    on = false;
    const moved = y.filter((v, i) => i && v !== y[i - 1]).length;
    fetch(location.origin + '/report', { method: 'POST', body: JSON.stringify({
      ua: navigator.userAgent, page: location.pathname, t, moved, travel: y[y.length - 1] - y[0], long }) });
    t = []; y = []; long = 0;
  }
  addEventListener('scroll', () => {
    last = performance.now();
    if (!on) { on = true; requestAnimationFrame(frame); }
  }, { passive: true });
})();
