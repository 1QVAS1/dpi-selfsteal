(function(){
  /* ---------- language switch (shared by all pages) ---------- */
  var root = document.documentElement;
  var titles = {ru: root.dataset.titleRu || document.title, en: root.dataset.titleEn || document.title};

  function setLang(l){
    root.lang = l;
    document.title = titles[l];
    document.querySelectorAll('.lang button').forEach(function(b){
      b.setAttribute('aria-pressed', b.dataset.set === l ? 'true' : 'false');
    });
    document.querySelectorAll('img[data-alt-ru]').forEach(function(img){
      img.alt = img.dataset['alt' + (l === 'ru' ? 'Ru' : 'En')];
    });
    try{ localStorage.setItem('ag-lang', l); }catch(e){}
  }

  var saved = null;
  try{ saved = localStorage.getItem('ag-lang'); }catch(e){}
  var nav = (navigator.language || 'ru').toLowerCase();
  setLang(saved || (nav.indexOf('ru') === 0 ? 'ru' : 'en'));

  document.querySelectorAll('.lang button').forEach(function(b){
    b.addEventListener('click', function(){ setLang(b.dataset.set); });
  });

  /* ---------- gallery filters + lightbox ---------- */
  var gal = document.querySelector('.gallery');
  if (!gal) return;

  document.querySelectorAll('.filters button').forEach(function(btn){
    btn.addEventListener('click', function(){
      var f = btn.dataset.f;
      document.querySelectorAll('.filters button').forEach(function(b){
        b.setAttribute('aria-pressed', b === btn ? 'true' : 'false');
      });
      gal.querySelectorAll('figure').forEach(function(fig){
        fig.style.display = (f === 'all' || fig.dataset.g === f) ? '' : 'none';
      });
    });
  });

  var lb = document.querySelector('.lb');
  var lbImg = lb.querySelector('img');
  var lbCap = lb.querySelector('figcaption');
  function open(fig){
    var img = fig.querySelector('img');
    lbImg.src = img.src; lbImg.alt = img.alt;
    lbCap.innerHTML = fig.querySelector('figcaption').innerHTML;
    lb.classList.add('open');
    lb.querySelector('.x').focus();
  }
  function close(){ lb.classList.remove('open'); }
  gal.querySelectorAll('figure').forEach(function(fig){
    fig.tabIndex = 0;
    fig.addEventListener('click', function(){ open(fig); });
    fig.addEventListener('keydown', function(e){ if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); open(fig); } });
  });
  lb.addEventListener('click', function(e){ if (e.target === lb || e.target.classList.contains('x')) close(); });
  document.addEventListener('keydown', function(e){ if (e.key === 'Escape') close(); });
})();
