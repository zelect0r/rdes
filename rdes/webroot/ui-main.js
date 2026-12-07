// rdes WebUI bootstrap: runs after all ui-*.js modules are loaded.

applyLang();
applyIntegrityVisibility();
refresh(true);
loadFlashStats();
autoCheckRdesUpdate();
rdesAutoUpdTimer = setInterval(autoCheckRdesUpdate, 14400000);

// Lazy init: expensive backend scans run only when the user opens the section
// that needs them, so page load stays fast. Each scan runs once.
const _lazyInit = {
  secBackup: () => loadInventory(true),
  secPayload: () => scanPayload(true),
  secRecovery: () => scanRecovery(true),
  sysupdSection: () => scanSysupd(true),
  losupdSection: () => scanLosupd(true),
  zamrSection: () => loadZamr(true),
};
const _lazyDone = {};
let _lazyOta = false, _lazyLos = false, _lazyGapps = false;
const _otaSec = document.getElementById('otaDevice');
const _losSec = document.getElementById('losDevice');
const _gappsSec = document.getElementById('gappsVendor');
const _openKey = 'rdes.openSections';
let _openSet = new Set();
try { _openSet = new Set((localStorage.getItem(_openKey) || '').split(',').filter(Boolean)); }
catch (e) {}
function _persistOpen() {
  try { localStorage.setItem(_openKey, [..._openSet].join(',')); } catch (e) {}
}
document.querySelectorAll('details').forEach(d => {
  if (d.id && _openSet.has(d.id)) d.open = true;
  function runLazy() {
    const jobs = [];
    let kind = null;
    if (_otaSec && d.contains(_otaSec)) kind = 'ota';
    else if (_losSec && d.contains(_losSec)) kind = 'los';
    else if (_gappsSec && d.contains(_gappsSec)) kind = 'gapps';
    const init = _lazyInit[d.id];
    if (init && !_lazyDone[d.id]) {
      jobs.push(Promise.resolve().then(init).then(() => { _lazyDone[d.id] = true; }));
    }
    if (kind === 'ota' && !_lazyOta) {
      _lazyOta = true;
      jobs.push(Promise.all([fetchOtaBranches(), fetchOtaDevices(true)]));
    } else if (kind === 'los' && !_lazyLos) {
      _lazyLos = true;
      jobs.push(fetchLosVersions());
    } else if (kind === 'gapps' && !_lazyGapps) {
      _lazyGapps = true;
      jobs.push(loadGappsVersions(true).then(() => loadGappsReleases('', true)));
    }
    if (jobs.length) {
      d.classList.add('lazy-loading');
      Promise.all(jobs).catch((e) => {
        try { sayRaw(localizeOut(String((e && e.message) || e)), 'err'); } catch (_) {}
      }).finally(() => d.classList.remove('lazy-loading'));
    }
  }
  if (d.open) {
    // Programmatically restored section: no toggle event fires, run lazy init directly.
    setTimeout(() => {
      try { d.scrollIntoView({ behavior: 'auto', block: 'start' }); } catch (e) {}
    }, 60);
    runLazy();
  }
  d.addEventListener('toggle', () => {
    if (d.open) _openSet.add(d.id); else _openSet.delete(d.id);
    _persistOpen();
    if (!d.open) return;
    setTimeout(() => {
      try { d.scrollIntoView({ behavior: 'auto', block: 'start' }); } catch (e) {}
    }, 60);
    runLazy();
  });
});
