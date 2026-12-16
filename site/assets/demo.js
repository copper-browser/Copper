/* The working copy of Copper's window (site/try/). The sites in it are made up; the window, its keys and
   what they do are Copper's (README "Keys"). In ?embed (the homepage's iframe) the first click or key
   posts {type:'copper-demo-click'} to the parent page, once. */
(function () {
  'use strict';
  var cw = document.getElementById('cw');
  if (!cw) return;
  var $ = function (s, r) { return (r || document).querySelector(s); };
  var $$ = function (s, r) { return Array.prototype.slice.call((r || document).querySelectorAll(s)); };
  var embed = document.documentElement.classList.contains('embed');
  var isMac = /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent);
  if (!isMac) $$('kbd[data-k]').forEach(function (k) { k.textContent = k.dataset.k.replace('⇧', 'Shift+').replace('⌘', 'Ctrl+').replace('⌃', 'Ctrl+'); });
  var live = $('#cw-live');
  function say(msg) { live.textContent = ''; setTimeout(function () { live.textContent = msg; }, 30); }

  /* favicons for the made-up sites: white glyphs on each site's colour, keyed by its letter */
  var S_ = ' viewBox="0 0 24 24" fill="none" stroke="#fff" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" width="72%" height="72%">';
  var ICONS = {
    L: '<svg' + S_ + '<path d="M5 4h11v16H6a1 1 0 0 1-1-1z"/><path d="M16 8h3v11a1 1 0 0 1-1 1h-2"/><path d="M8 8h5M8 12h5M8 16h3"/></svg>',
    G: '<svg viewBox="0 0 16 16" fill="#fff" width="78%" height="78%"><path d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.013 8.013 0 0 0 16 8c0-4.42-3.58-8-8-8z"/></svg>',
    R: '<svg' + S_ + '<path d="M5 13c0-4 3-7 7-7s7 3 7 7v5H5z"/><path d="M9 10l1.5 2M12 9.5v2.5M15 10l-1.5 2"/></svg>',
    W: '<svg' + S_ + '<circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M2 12h2M20 12h2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/></svg>',
    K: '<svg' + S_ + '<path d="M12 3c1 3 5 5 5 10a5 5 0 0 1-10 0c0-3 2-4 2-6 1 1 2 2 2 3 0-3 0-5 1-7z"/></svg>',
    M: '<svg' + S_ + '<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M3.5 6.5L12 13l8.5-6.5"/></svg>',
    D: '<svg' + S_ + '<path d="M6 3h8l4 4v14H6z"/><path d="M14 3v4h4M9 12h6M9 16h6"/></svg>',
    N: '<svg' + S_ + '<path d="M4 20l1-4L16 5l3 3L8 19z"/><path d="M14 7l3 3"/></svg>',
    C: '<svg' + S_ + '<rect x="3" y="5" width="18" height="16" rx="2"/><path d="M3 10h18M8 3v4M16 3v4"/></svg>',
    '♪': '<svg' + S_ + '<path d="M9 18V5l11-2v13"/><circle cx="6.5" cy="18" r="2.5"/><circle cx="17.5" cy="16" r="2.5"/></svg>'
  };
  ICONS.I = ICONS.M;
  /* ---------- the made-up sites: each one a whole page (header, body, footer) so it fills the window ---------- */
  function head(name, color, letter, links, right) {
    return '<header class="sh"><b class="sh-logo"><i style="background:' + color + '">' + (ICONS[letter] || letter) + '</i>' + name + '</b>' +
      '<nav class="sh-nav">' + links.map(function (l, i) { return '<span' + (i ? '' : ' class="on"') + '>' + l + '</span>'; }).join('') + '</nav>' +
      (right ? '<span class="sh-r">' + right + '</span>' : '') + '</header>';
  }
  function foot(name) { return '<footer class="sf"><span>' + name + '</span><span>About</span><span>Privacy</span><span>Contact</span></footer>'; }
  function page(top, html, name, extra, wide) {
    return '<div class="cw-scroll" tabindex="-1">' + top + '<div class="pg' + (wide ? ' wide' : '') + '">' + html + '</div>' + foot(name) + '</div>' + (extra || '');
  }
  function rows(list) { return '<ul class="rows">' + list.map(function (r) { return '<li><span>' + r[0] + '</span><span>' + r[1] + '</span></li>'; }).join('') + '</ul>'; }
  var CLOCK = '<svg viewBox="0 0 120 120" aria-hidden="true"><circle cx="60" cy="60" r="52" fill="#FBF6EE" stroke="#3B2A1E" stroke-width="5"/>' +
    [0, 30, 60, 90, 120, 150, 180, 210, 240, 270, 300, 330].map(function (d) { return '<rect x="58.5" y="13" width="3" height="' + (d % 90 ? 6 : 11) + '" fill="#3B2A1E" transform="rotate(' + d + ' 60 60)"/>'; }).join('') +
    '<rect x="57.5" y="30" width="5" height="34" rx="2.5" fill="#3B2A1E" transform="rotate(212 60 60)"/><rect x="58.5" y="18" width="3" height="46" rx="1.5" fill="#3B2A1E" transform="rotate(24 60 60)"/><circle cx="60" cy="60" r="4.5" fill="#B5452F"/></svg>';
  var PAGES = {
    ledger: function () {
      return page(head('Morning Ledger', '#8A5A2B', 'L', ['News', 'Harbour', 'Opinion', 'Weather'], '<span class="fakebtn">Subscribe</span>'),
        '<p class="kick">Harbour</p>' +
        '<h3>The harbour clock has been four minutes fast for sixty years</h3>' +
        '<p class="dek">Nobody on the quay remembers who set it. The ferries leave by it anyway, and so, it turns out, does most of the town.</p>' +
        '<p class="by">By Inês Duarte · 4 min read</p>' +
        '<figure class="art art-sky">' + CLOCK + '<figcaption>The clock on the harbour office, at what it says is seven minutes past one.</figcaption></figure>' +
        '<p>The last keeper retired in 1998 and left a note in the case: <em>do not correct</em>. The council has voted twice to fix it, and twice to leave it as it is.</p>' +
        '<aside class="promo" data-hide="promo" data-label="newsletter box"><span>Get the Ledger in your inbox, every morning.</span><span class="fakebtn">Sign up</span></aside>' +
        '<p>The ferry office keeps its own timetable four minutes early to match. Visitors who set their watches by the tower miss nothing. Visitors who don’t find out on the first morning.</p>' +
        '<p>“If it were right,” says the harbourmaster, “we would all be late.”</p>' +
        '<h4>More from the Ledger</h4>' + rows([['Fish market moves to Thursdays', 'Harbour'], ['Letters: leave the clock alone', 'Opinion'], ['Fog until noon, then sun', 'Weather']]),
        'Morning Ledger',
        '<div class="cookie" data-hide="cookie" data-label="cookie banner"><p>We use cookies to make this site work and to understand how it is used.</p><div class="acts"><span class="fakebtn ghost">Manage</span><span class="fakebtn">Accept all</span></div></div>');
    },
    readme: function () {
      return page(head('copper-browser / Copper', '#24292F', 'G', ['Code', 'Issues', 'Pull requests', 'Actions'], '<span class="fakebtn ghost">★ Star</span>'),
        '<ul class="files">' + [['Sources', 'The app, in Swift'], ['Tests', 'Unit and UI tests'], ['docs', 'How each feature works'], ['site', 'copper.exowatt.com'], ['README.md', ''], ['LICENSE', 'Apache-2.0']].map(function (f) {
          return '<li><span class="fi' + (/\./.test(f[0]) || f[0] === 'LICENSE' ? ' doc' : '') + '"></span><span>' + f[0] + '</span><span>' + f[1] + '</span></li>';
        }).join('') + '</ul>' +
        '<div class="readme"><p class="kick">README.md</p><h3>Copper</h3><p>An open source Mac browser on WebKit, made by Collin and Felipe.</p>' +
        '<p>Tabs go down the left or across the top. An MCP server is built in, so the agent you already pay for can drive it.</p>' +
        rows([['Language', 'Swift'], ['Engine', 'WebKit'], ['License', 'Apache-2.0']]) +
        '<h4>Keys</h4>' + rows([['Find a tab', '⌘K'], ['Split view', '⇧⌘D'], ['Tabs on top or on the left', '⇧⌘S'], ['Hide the sidebar', '⌘S'], ['Hide part of a page', '⇧⌘H']]) + '</div>',
        'github.com', '', true);
    },
    bread: function () {
      return page(head('Recipes', '#C9822B', 'R', ['Bread', 'Dinner', 'Baking', 'Seasonal'], 'Search'),
        '<p class="kick">Bread</p><h3>Sunday bread</h3><p class="dek">Ten minutes of work, then it rests overnight.</p>' +
        '<p class="chips"><span>Work 10 min</span><span>Rest 12 h</span><span>Bake 45 min</span><span>1 loaf</span></p>' +
        '<figure class="art art-warm"><svg viewBox="0 0 200 90" aria-hidden="true"><ellipse cx="100" cy="70" rx="86" ry="10" fill="rgba(60,30,10,.18)"/><path d="M22 64c0-30 36-50 78-50s78 20 78 50c0 6-6 8-78 8S22 70 22 64z" fill="#C98A4B"/><path d="M60 30c8 6 10 18 6 30M96 22c8 8 10 22 6 36M132 28c8 6 10 18 6 30" stroke="#F1D2A6" stroke-width="5" stroke-linecap="round" fill="none"/></svg></figure>' +
        '<div class="cols"><div><h4>Ingredients</h4><ul><li>500 g bread flour</li><li>360 g water</li><li>10 g salt</li><li>2 g dried yeast</li></ul></div>' +
        '<div><h4>Method</h4><ol><li>Mix everything in a big bowl until no flour shows.</li><li>Cover and leave it on the counter overnight.</li><li>Shape it, then give it an hour.</li><li>Bake in a hot pot, 30 min lid on, 15 off.</li></ol></div></div>' +
        '<aside class="promo" data-hide="related" data-label="related recipes"><span>You might also like: 14 breads for a lazy weekend</span><span class="fakebtn ghost">See all</span></aside>',
        'Recipes');
    },
    weather: function () {
      var hrs = [['Now', '☀', '21°'], ['14:00', '☀', '22°'], ['15:00', '☀', '22°'], ['16:00', '⛅', '21°'], ['17:00', '⛅', '20°'], ['18:00', '☀', '19°'], ['19:00', '☾', '18°'], ['20:00', '☾', '17°']];
      return page(head('Weather', '#2D8BC9', 'W', ['Today', 'Hourly', '10 days', 'Maps'], 'Lisbon'),
        '<div class="now"><div class="big">21°</div><div><b>Clear</b><p>Light wind from the north-west. Feels like 20°.</p></div></div>' +
        '<ul class="hours">' + hrs.map(function (h) { return '<li><span>' + h[0] + '</span><i aria-hidden="true">' + h[1] + '</i><b>' + h[2] + '</b></li>'; }).join('') + '</ul>' +
        '<ul class="tiles"><li><span>Wind</span><b>14 km/h</b></li><li><span>Humidity</span><b>58%</b></li><li><span>UV</span><b>3, moderate</b></li><li><span>Sunset</span><b>17:17</b></li></ul>' +
        '<h4>Next days</h4>' + rows([['Wednesday', '☀  22° · 15°'], ['Thursday', '⛅  20° · 14°'], ['Friday', '☂  19° · 14°'], ['Saturday', '⛅  20° · 13°'], ['Sunday', '☀  21° · 14°'], ['Monday', '☀  22° · 15°']]),
        'Weather', '', true);
    },
    kiln: function () {
      return page(head('Studio Kiln', '#B5452F', 'K', ['Schedule', 'Classes', 'Members', 'Shop'], 'Sign in'),
        '<p class="kick">Firing schedule</p><h3>Glaze firing, Saturday</h3><p class="dek">Load by Friday at six. Shelves fill in the order pots arrive.</p>' +
        '<aside class="promo" data-hide="banner" data-label="membership banner"><span>Members fire at half price. Join the studio.</span><span class="fakebtn">Join</span></aside>' +
        rows([['Bisque', 'Thu · 1000 °C'], ['Glaze', 'Sat · 1240 °C'], ['Cool down', 'Sun · all day'], ['Unload', 'Mon · 9:00']]) +
        '<h4>Shelves</h4><ul class="shelves"><li><span>A</span><i style="--f: 1"></i><b>Full</b></li><li><span>B</span><i style="--f: .6"></i><b>6 of 10</b></li><li><span>C</span><i style="--f: .2"></i><b>2 of 10</b></li></ul>' +
        '<p>Wax the feet of every pot. Anything that runs onto a shelf is yours to grind off.</p>' +
        '<h4>Classes this week</h4>' + rows([['Wheel throwing, beginners', 'Tue · 18:30'], ['Glazing with ash', 'Thu · 18:30'], ['Open studio', 'Sat · 10:00']]),
        'Studio Kiln');
    },
    inbox: function () {
      var m = [['Studio', 'The new type specimens', 'Three weights are in. The italic still needs work.', '9:41', 1], ['Rui Costa', 'Lunch on Thursday?', 'The place by the market, around one?', '9:12', 1], ['Kiln', 'Your glaze firing is booked', 'Shelf B, Saturday. Load by Friday at six.', '8:30', 1],
        ['Billing', 'Invoice for September', 'Attached, due in 30 days.', 'Mon'], ['Marta', 'Photos from the weekend', '42 photos, shared with you.', 'Sun'], ['Docs', 'Plan for the quarter: 3 comments', 'Ana: can the archive ship in week 2?', 'Sat'], ['Recipes', 'Your saved recipe', 'Sunday bread, ten minutes of work.', 'Fri'],
        ['Ferry office', 'Winter timetable', 'From Monday the 7:10 leaves at 7:06.', 'Thu'], ['Ana', 'Archive: first cut', 'Here is what ships in week 2.', 'Thu'], ['Weather', 'Rain on Friday', 'Take a coat for the market.', 'Wed'], ['Morning Ledger', 'Today: the harbour clock', 'Four minutes fast for sixty years.', 'Tue'], ['Studio', 'Shelf B is yours', 'Bring the pots by Friday at six.', 'Tue']];
      return page(head('Mail', '#2F6FB5', 'M', ['Inbox', 'Starred', 'Sent', 'Drafts'], '<span class="fakebtn">Compose</span>'),
        '<h3>Inbox <small>3 unread</small></h3><ul class="mail">' + m.map(function (x) {
          return '<li' + (x[4] ? ' class="new"' : '') + '><b>' + x[0] + '</b><span><span class="subj">' + x[1] + '</span> <span class="snip">' + x[2] + '</span></span><time>' + x[3] + '</time></li>';
        }).join('') + '</ul>',
        'Mail', '', true);
    },
    plan: function () {
      return page(head('Docs', '#2E8B57', 'D', ['File', 'Edit', 'View', 'Share'], 'Edited 2 hours ago'),
        '<h3>Plan for the quarter</h3><p class="dek">Three projects this quarter. Each one gets a week of work before review.</p>' +
        '<table class="tbl"><thead><tr><th>Project</th><th>Owner</th><th>Review</th></tr></thead><tbody><tr><td>Ship the archive</td><td>Ana</td><td>Week 2</td></tr><tr><td>Rewrite the onboarding</td><td>Rui</td><td>Week 5</td></tr><tr><td>Close the old tracker</td><td>Marta</td><td>Week 8</td></tr></tbody></table>' +
        '<h4>How we review</h4><p>Each owner shows the work, not slides. Anything that slips moves to the next review, once.</p>' +
        '<h4>Timeline</h4>' + rows([['Week 1', 'Kick-off, scope each project'], ['Week 2', 'Archive review'], ['Week 5', 'Onboarding review'], ['Week 8', 'Tracker closed'], ['Week 12', 'Look back']]) +
        '<h4>Not this quarter</h4><ul><li>A new logo</li><li>The mobile app</li></ul>',
        'Docs');
    },
    notes: function () {
      return page(head('Notes', '#B8902B', 'N', ['All notes', 'Shared', 'Trash'], 'Design review'),
        '<p class="kick">Shared with the studio</p><h3>Design review</h3><p class="dek">The current tab is paper on the column, with a heavier title. The others stay plain.</p>' +
        '<ul class="checks"><li class="done">Pick the paper colour for the current tab</li><li class="done">Heavier title on the current tab</li><li>Try the space’s colour on the bar</li><li>Check it in dark mode</li><li>Show it with two tabs side by side</li></ul>' +
        '<h4>Decided</h4><ul><li>The current tab gets paper, the others stay plain.</li><li>The bar takes the space’s colour, not the accent.</li></ul>' +
        '<h4>Still open</h4><ul><li>How heavy is too heavy for the title?</li><li>Does the bar need to animate when the tab changes?</li></ul>' +
        '<p>Put two tabs side by side with ⇧⌘D and look at both at once.</p>',
        'Notes');
    },
    calendar: function () {
      return page(head('Calendar', '#D2553F', 'C', ['Day', 'Week', 'Month'], 'Today'),
        '<h3>Today <small>5 events</small></h3><ul class="day">' + [['8:00'], ['9:00', 'Standup', '9:00 – 9:15', '#3A78C9'], ['10:00'], ['11:00', 'Design review', 'Studio, room 2', '#B8902B'], ['12:00'], ['13:00', 'Lunch with Rui', 'By the market', '#2E8B57'], ['14:00'], ['15:00', 'Pick up from the kiln', 'Studio Kiln, 15:30', '#B5452F'], ['16:00'], ['17:00'], ['18:00', 'Bread: shape and rest', 'Home', '#C9822B'], ['19:00']].map(function (e) {
          return '<li' + (e[1] ? ' style="--c:' + e[3] + '"' : '') + '><time>' + e[0] + '</time>' + (e[1] ? '<span><b>' + e[1] + '</b><small>' + e[2] + '</small></span>' : '<span class="free"></span>') + '</li>';
        }).join('') + '</ul>',
        'Calendar', '', true);
    },
    music: function () {
      var t = [['Harbour Lights', 'The Quayside', '3:41'], ['Four Minutes Fast', 'The Quayside', '2:58'], ['Low Tide', 'Marta Reis', '4:12'], ['Ferry at Six', 'The Quayside', '3:05'], ['Salt and Rust', 'Copperline', '3:37'], ['North-West Wind', 'Marta Reis', '4:44'], ['Quay Street', 'Copperline', '3:12'], ['The Last Ferry', 'The Quayside', '5:01'], ['Verdigris', 'Copperline', '3:48']];
      return page(head('Music', '#C43F7A', '♪', ['Listen now', 'Library', 'Radio'], ''),
        '<div class="album"><i aria-hidden="true"></i><div><p class="kick">Playlist</p><h3>Sunday morning</h3><p>9 songs, 34 minutes</p><span class="fakebtn">▶ Play</span></div></div>' +
        '<ol class="tracks">' + t.map(function (x, i) { return '<li' + (i ? '' : ' class="on"') + '><span>' + (i + 1) + '</span><b>' + x[0] + '</b><span>' + x[1] + '</span><time>' + x[2] + '</time></li>'; }).join('') + '</ol>',
        'Music', '', true);
    }
  };
  function tab(id, letter, color, title, host, page) { return { id: id, letter: letter, color: color, title: title, host: host, page: page }; }
  function fresh() {
    return {
      pins: [
        tab('cal', 'C', '#D2553F', 'Calendar', 'calendar.example.com', PAGES.calendar),
        tab('mail', 'M', '#3A78C9', 'Mail', 'mail.example.com', PAGES.inbox),
        tab('mus', '♪', '#C43F7A', 'Music', 'music.example.com', PAGES.music)
      ],
      order: ['copper', 'patina', 'ember'],
      spaces: {
        copper: { name: 'Copper', icon: '', tabs: [
          tab('ledger', 'L', '#8A5A2B', 'The harbour clock is four minutes fast', 'morningledger.example', PAGES.ledger),
          tab('readme', 'G', '#24292F', 'copper-browser/Copper', 'github.com', PAGES.readme),
          tab('bread', 'R', '#C9822B', 'Sunday bread', 'recipes.example.com', PAGES.bread)
        ], active: 'ledger', split: null },
        patina: { name: 'Patina', icon: '🌊', tabs: [
          tab('inbox', 'I', '#2F6FB5', 'Inbox (3)', 'mail.example.com', PAGES.inbox),
          tab('plan', 'D', '#2E8B57', 'Plan for the quarter', 'docs.example.com', PAGES.plan),
          tab('notes', 'N', '#B8902B', 'Design review notes', 'notes.example.com', PAGES.notes)
        ], active: 'inbox', split: null },
        ember: { name: 'Ember', icon: '🔥', tabs: [
          tab('kiln', 'K', '#B5452F', 'Glaze firing, Saturday', 'kiln.example.com', PAGES.kiln),
          tab('weather', 'W', '#2D8BC9', 'Lisbon Weather', 'weather.example.com', PAGES.weather)
        ], active: 'kiln', split: null }
      }
    };
  }

  /* ---------- state ---------- */
  var S, space, hidden, hiding, userLayout = null, seq = 0, cookieOut = false;
  var pinsEl = $('#cw-pins'), tabsEl = $('#cw-tabs'), rowsEl = $('#cw-rows'), labelEl = $('#cw-label'), markEl = $('#cw-mark');
  var main = $('#cw-main'), addr = $('#cw-addr'), strip = $('#cw-strip');
  var bar = $('#cw-bar'), toast = $('#cw-toast'), scrim = $('#cw-scrim'), q = $('#cw-q'), list = $('#cw-list');
  var narrow = window.matchMedia('(max-width: 640px)');

  function sp() { return S.spaces[space]; }
  function find(id) {
    var p = S.pins.filter(function (x) { return x.id === id; })[0];
    if (p) return { tab: p, space: space, pin: true };
    for (var k in S.spaces) { var t = S.spaces[k].tabs.filter(function (x) { return x.id === id; })[0]; if (t) return { tab: t, space: k }; }
    return null;
  }
  function current() { return find(sp().active).tab; }
  function fav(t) {
    var f = document.createElement('span'); f.className = 'cw-fav'; f.setAttribute('aria-hidden', 'true');
    f.style.background = t.color;
    if (t.query == null && ICONS[t.letter]) f.innerHTML = ICONS[t.letter]; else f.textContent = t.letter; // typed tabs stay text-only
    return f;
  }
  function tabButton(t, isPin) {
    var b = document.createElement('button');
    b.type = 'button'; b.className = isPin ? 'cw-pin' : 'cw-tab';
    b.id = 'cwt-' + t.id; b.dataset.id = t.id;
    b.setAttribute('role', 'tab'); b.setAttribute('aria-controls', 'cw-main');
    b.appendChild(fav(t));
    if (isPin) { b.setAttribute('aria-label', t.title + ' (pinned)'); b.title = t.title; }
    else { var n = document.createElement('span'); n.className = 'cw-title'; n.textContent = t.title; b.appendChild(n); }
    return b;
  }
  function chipContent(k) {
    var s = S.spaces[k];
    if (s.icon) return s.icon;
    return '<span class="orb"></span>';
  }
  function renderStrip() {
    strip.replaceChildren();
    S.order.forEach(function (k, i) {
      var b = document.createElement('button');
      b.type = 'button'; b.className = 'cw-chip'; b.dataset.space = k;
      b.title = S.spaces[k].name + ' · ⌃' + (i + 1);
      b.setAttribute('aria-label', S.spaces[k].name + ' space');
      b.setAttribute('aria-pressed', String(k === space));
      b.innerHTML = '<span aria-hidden="true">' + chipContent(k) + '</span>';
      strip.appendChild(b);
    });
    var n = document.createElement('span'); n.className = 'cw-sp-name'; n.setAttribute('aria-hidden', 'true'); n.textContent = '⌃1–3';
    strip.appendChild(n);
  }
  function renderSide() {
    cw.dataset.space = space;
    labelEl.textContent = sp().name;
    markEl.innerHTML = chipContent(space);
    pinsEl.replaceChildren.apply(pinsEl, S.pins.map(function (t) { return tabButton(t, true); }));
    tabsEl.replaceChildren.apply(tabsEl, sp().tabs.map(function (t) { return tabButton(t, false); }));
    $$('.cw-chip', strip).forEach(function (b) { b.setAttribute('aria-pressed', String(b.dataset.space === space)); });
    markSelected();
  }
  function splitOn() {
    var s = sp().split;
    return s && s.indexOf(sp().active) >= 0 ? s : null;
  }
  function markSelected() {
    var a = sp().active, s = splitOn(), all = sp().split || [];
    $$('[role="tab"]', cw).forEach(function (b) {
      var on = b.dataset.id === a;
      b.setAttribute('aria-selected', String(on)); b.tabIndex = on ? 0 : -1;
      b.classList.toggle('paired', !!s && !on && s.indexOf(b.dataset.id) >= 0);
      b.classList.toggle('in-split', all.indexOf(b.dataset.id) >= 0);
    });
    if (!$('[aria-selected="true"]', pinsEl) && pinsEl.firstChild) pinsEl.firstChild.tabIndex = 0;
    var t = current();
    addr.querySelector('span').textContent = t.host;
    main.setAttribute('aria-labelledby', 'cwt-' + a);
  }
  function paneFor(t) {
    var pane = document.createElement('div');
    pane.className = 'cw-pane'; pane.dataset.id = t.id;
    if (t.query != null) pane.appendChild(newTabPage(t)); else pane.innerHTML = t.page();
    var set = hidden[t.host] || {};
    $$('[data-hide]', pane).forEach(function (el) { if (set[el.dataset.hide] || (el.dataset.hide === 'cookie' && !cookieOut)) el.classList.add('gone'); });
    return pane;
  }
  function renderPage() {
    var s = splitOn(), a = sp().active;
    var order = sp().tabs.map(function (t) { return t.id; });
    var ids = s ? s.slice().sort(function (x, y) { return order.indexOf(x) - order.indexOf(y); }) : [a];
    var panes = ids.map(function (id) { var p = paneFor(find(id).tab); p.classList.toggle('focus', id === a); return p; });
    main.replaceChildren.apply(main, panes);
    if (s) main.dataset.split = ''; else delete main.dataset.split;
    armHideables();
  }
  // what you typed in ⌘K or the address field: user text, so textContent only
  function newTabPage(t) {
    var sc = document.createElement('div'); sc.className = 'cw-scroll'; sc.tabIndex = -1;
    var pg = document.createElement('div'); pg.className = 'pg blank';
    var f = fav(t); f.className = 'cw-fav big';
    var s = document.createElement('p'); s.className = 'kick'; s.textContent = t.search ? 'Search' : t.host;
    var h = document.createElement('h3'); h.textContent = t.search ? '“' + t.query + '”' : t.query;
    var p = document.createElement('p');
    p.textContent = t.search
      ? 'In Copper this is your search engine’s page. Your words go to it when you press Return, not before.'
      : 'In Copper this is the page itself. The field finishes addresses from your own history and sends nothing until you press Return.';
    pg.appendChild(f); pg.appendChild(s); pg.appendChild(h); pg.appendChild(p); sc.appendChild(pg);
    return sc;
  }
  function select(id, focus) {
    var hit = find(id); if (!hit) return;
    var changed = hit.space !== space;
    space = hit.space; sp().active = id;
    if (changed) renderSide(); else markSelected();
    renderPage();
    if (focus) { var b = document.getElementById('cwt-' + id); if (b) b.focus(); }
  }
  function switchSpace(k, focus) {
    if (k === space || !S.spaces[k]) return;
    var from = S.order.indexOf(space), to = S.order.indexOf(k);
    space = k; renderSide(); renderPage();
    rowsEl.classList.remove('from-right', 'from-left'); void rowsEl.offsetWidth;
    rowsEl.classList.add(to > from ? 'from-right' : 'from-left');
    say(sp().name + ' space');
    if (focus) { var b = $('.cw-chip[data-space="' + k + '"]', strip); if (b) b.focus(); }
  }

  cw.querySelector('.cw-side').addEventListener('click', function (e) {
    var b = e.target.closest('[role="tab"]'); if (b) { select(b.dataset.id); return; }
    var c = e.target.closest('.cw-chip'); if (c) switchSpace(c.dataset.space);
  });
  cw.querySelector('.cw-side').addEventListener('keydown', function (e) {
    var b = e.target.closest('[role="tab"]'); if (!b) return;
    var group = $$('[role="tab"]', b.parentNode), i = group.indexOf(b), n = group.length, j = null;
    var vertical = cw.dataset.layout === 'side' && b.parentNode === tabsEl;
    var next = vertical ? 'ArrowDown' : 'ArrowRight', prev = vertical ? 'ArrowUp' : 'ArrowLeft';
    if (e.key === next) j = (i + 1) % n; else if (e.key === prev) j = (i - 1 + n) % n;
    else if (e.key === 'Home') j = 0; else if (e.key === 'End') j = n - 1;
    if (j === null) return;
    e.preventDefault(); select(group[j].dataset.id, true);
  });
  // a click in a split's other pane makes it the current tab
  main.addEventListener('mousedown', function (e) {
    if (hiding || main.dataset.split == null) return;
    var p = e.target.closest('.cw-pane');
    if (p && p.dataset.id !== sp().active) { sp().active = p.dataset.id; markSelected(); $$('.cw-pane', main).forEach(function (x) { x.classList.toggle('focus', x === p); }); }
  });

  /* ---------- split view (⇧⌘D) ---------- */
  function toggleSplit() {
    var s = sp();
    if (splitOn()) { s.split = null; renderSide(); renderPage(); say('Split closed'); return; }
    if (find(s.active).pin) { say('Split view takes two tabs from the space'); return; }
    var i = s.tabs.map(function (t) { return t.id; }).indexOf(s.active);
    if (s.tabs.length < 2) { say('Open another tab to split with'); return; }
    var other = s.tabs[i + 1] || s.tabs[i - 1];
    s.split = [s.active, other.id];
    renderSide(); renderPage();
    say(current().title + ' and ' + other.title + ' side by side');
  }

  /* ---------- ⌘K / ⌘L / ⌘T ---------- */
  var results = [], cursor = 0, lastFocus = null;
  function score(query, text) {
    var t = text.toLowerCase(), qq = query.toLowerCase();
    var at = t.indexOf(qq);
    if (at >= 0) { var idx = []; for (var i = 0; i < qq.length; i++) idx.push(at + i); return { s: 100 - at + (at === 0 || /\W/.test(t[at - 1]) ? 20 : 0), idx: idx }; }
    var ix = [], from = 0, s = 0;
    for (var c = 0; c < qq.length; c++) {
      if (qq[c] === ' ') continue;
      var k = t.indexOf(qq[c], from); if (k < 0) return null;
      if (ix.length && k === ix[ix.length - 1] + 1) s += 3;
      if (k === 0 || /\W/.test(t[k - 1])) s += 4;
      ix.push(k); from = k + 1;
    }
    return ix.length ? { s: s - (ix[ix.length - 1] - ix[0]) * .1, idx: ix } : null;
  }
  function looksLikeAddress(v) { return /^(https?:\/\/)?[\w-]+(\.[\w-]+)+(\/\S*)?$/i.test(v); }
  function candidates() {
    var out = S.pins.map(function (t) { return { tab: t, space: null }; });
    [space].concat(S.order.filter(function (k) { return k !== space; })).forEach(function (k) {
      S.spaces[k].tabs.forEach(function (t) { out.push({ tab: t, space: k }); });
    });
    return out;
  }
  function renderList() {
    var v = q.value.trim();
    results = [];
    candidates().forEach(function (c) {
      if (!v) { results.push({ tab: c.tab, space: c.space, idx: [], s: 0 }); return; }
      var m = score(v, c.tab.title), h = score(v, c.tab.host);
      var best = m && (!h || m.s >= h.s - 5) ? m : null;
      if (best) results.push({ tab: c.tab, space: c.space, idx: best.idx, s: best.s });
      else if (h) results.push({ tab: c.tab, space: c.space, idx: [], s: h.s - 10 });
    });
    if (v) results.sort(function (a, b) { return b.s - a.s; });
    results = results.slice(0, 7);
    if (v) results.push({ go: v, address: looksLikeAddress(v) });
    cursor = Math.max(0, Math.min(cursor, results.length - 1));
    list.replaceChildren();
    results.forEach(function (r, i) {
      var li = document.createElement('li');
      li.id = 'cwr-' + i; li.setAttribute('role', 'option'); li.setAttribute('aria-selected', String(i === cursor));
      var t = document.createElement('span'); t.className = 't';
      var s = document.createElement('span'); s.className = 's';
      if (r.go) {
        t.textContent = r.address ? 'Go to ' + r.go : 'Search for “' + r.go + '”';
        s.textContent = 'Return';
      } else {
        li.appendChild(fav(r.tab));
        var title = r.tab.title, set = {}; r.idx.forEach(function (k) { set[k] = 1; });
        var run = '', inMark = false;
        var flush = function () { if (!run) return; if (inMark) { var m = document.createElement('mark'); m.textContent = run; t.appendChild(m); } else t.appendChild(document.createTextNode(run)); run = ''; };
        for (var c = 0; c < title.length; c++) { var on = !!set[c]; if (on !== inMark) { flush(); inMark = on; } run += title[c]; }
        flush();
        s.textContent = r.space === null ? 'Pinned' : (r.tab.id === sp().active && r.space === space ? 'Current tab' : S.spaces[r.space].name);
      }
      li.appendChild(t); li.appendChild(s);
      li.addEventListener('mousedown', function (e) { e.preventDefault(); });
      li.addEventListener('click', function () { cursor = i; choose(); });
      list.appendChild(li);
    });
    if (!results.length) { var e = document.createElement('li'); e.className = 'empty'; e.textContent = 'Type to find a tab'; list.appendChild(e); }
    q.setAttribute('aria-activedescendant', results.length ? 'cwr-' + cursor : '');
    var sel = $('#cwr-' + cursor); if (sel && sel.scrollIntoView) sel.scrollIntoView({ block: 'nearest' });
  }
  function openPalette(seed, selectAll) {
    if (hiding) stopHide();
    if (!scrim.hidden) { q.select(); return; }
    lastFocus = document.activeElement;
    scrim.hidden = false; q.value = seed || ''; cursor = 0; renderList(); q.focus();
    if (selectAll) q.select();
    $$('[data-act="find"]').forEach(function (h) { h.setAttribute('aria-expanded', 'true'); });
  }
  function closePalette(restore) {
    if (scrim.hidden) return;
    scrim.hidden = true;
    $$('[data-act="find"]').forEach(function (h) { h.setAttribute('aria-expanded', 'false'); });
    if (restore !== false && lastFocus && document.contains(lastFocus)) lastFocus.focus();
  }
  function choose() {
    var r = results[cursor]; if (!r) return;
    closePalette(false);
    if (r.go) {
      var v = r.go, id = 'new' + (++seq);
      var host = r.address ? v.replace(/^https?:\/\//, '').split('/')[0] : 'search';
      var t = { id: id, letter: (r.address ? host : v).charAt(0).toUpperCase(), color: '#7A7068', title: r.address ? host : v, host: host, query: v, search: !r.address };
      var row = sp().tabs; row.push(t);
      if (row.length > 7) { var gone = row.splice(0, 1)[0]; if (sp().split && sp().split.indexOf(gone.id) >= 0) sp().split = null; }
      sp().active = id; renderSide(); renderPage();
      say('Opened ' + t.title + ' in a new tab');
    } else {
      select(r.tab.id);
      say('Switched to ' + r.tab.title);
    }
    var b = document.getElementById('cwt-' + sp().active); if (b) b.focus();
  }
  q.addEventListener('input', function () { cursor = 0; renderList(); });
  q.addEventListener('keydown', function (e) {
    if (e.key === 'ArrowDown') { e.preventDefault(); cursor = (cursor + 1) % results.length; renderList(); }
    else if (e.key === 'ArrowUp') { e.preventDefault(); cursor = (cursor - 1 + results.length) % results.length; renderList(); }
    else if (e.key === 'Enter') { e.preventDefault(); choose(); }
    else if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); closePalette(); }
    else if (e.key === 'Tab') { e.preventDefault(); }
  });
  scrim.addEventListener('mousedown', function (e) { if (e.target === scrim) { e.preventDefault(); closePalette(); } });
  $('#cw-new').addEventListener('click', function () { openPalette(''); });
  addr.addEventListener('click', function () { var t = current(); openPalette(t.query || t.host, true); });

  /* ---------- hide anything (⇧⌘H) ---------- */
  var toastTimer, lastHidden = null;
  function armHideables() {
    $$('[data-hide]', main).forEach(function (el) {
      if (hiding) { el.tabIndex = 0; el.setAttribute('role', 'button'); el.setAttribute('aria-label', 'Hide the ' + el.dataset.label); }
      else { el.removeAttribute('tabindex'); el.removeAttribute('role'); el.removeAttribute('aria-label'); }
    });
  }
  function startHide() {
    closePalette(false);
    if (!$('[data-hide]:not(.gone)', main)) {
      var lh = hidden['morningledger.example'] || {};
      if (!(lh.cookie && lh.promo)) select('ledger');
    }
    // the Ledger's cookie banner stays out of the way until there is something to hide it with
    if (!cookieOut && $('.cw-pane[data-id="ledger"]', main)) { cookieOut = true; renderPage(); }
    hiding = true; cw.classList.add('hiding'); bar.hidden = false; toast.hidden = true;
    $$('[data-act="hide"]').forEach(function (h) { h.setAttribute('aria-pressed', 'true'); });
    armHideables();
    var first = $('[data-hide]:not(.gone)', main);
    say(first ? 'Hide mode. Choose something on the page to hide, or press Escape.' : 'Hide mode. Nothing left to hide on this page. Press Escape.');
    if (first && cw.contains(document.activeElement)) first.focus();
  }
  function stopHide() {
    hiding = false; cw.classList.remove('hiding'); bar.hidden = true;
    $$('[data-act="hide"]').forEach(function (h) { h.setAttribute('aria-pressed', 'false'); });
    armHideables();
  }
  function hideEl(el) {
    var t = find(el.closest('.cw-pane').dataset.id).tab, key = el.dataset.hide;
    (hidden[t.host] = hidden[t.host] || {})[key] = true;
    el.classList.add('gone'); stopHide();
    lastHidden = { host: t.host, key: key };
    $('span', toast).textContent = 'Hidden on ' + t.host + '. Still gone next time.';
    toast.hidden = false; clearTimeout(toastTimer); toastTimer = setTimeout(function () { toast.hidden = true; }, 6000);
    say('Hid the ' + el.dataset.label + ' on ' + t.host + '. It stays hidden next time.');
    var sc = $('.cw-scroll', el.closest('.cw-pane')); if (sc) sc.focus();
  }
  main.addEventListener('click', function (e) {
    if (!hiding) return;
    var el = e.target.closest('[data-hide]'); e.preventDefault();
    if (el) hideEl(el);
  });
  main.addEventListener('keydown', function (e) {
    if (!hiding) return;
    var el = e.target.closest('[data-hide]');
    if (el && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); hideEl(el); }
  });
  $('button', toast).addEventListener('click', function () {
    if (!lastHidden) return;
    delete (hidden[lastHidden.host] || {})[lastHidden.key];
    toast.hidden = true; renderPage(); say('Shown again');
  });

  /* ---------- layout (⇧⌘S) and folding the column (⌘S) ---------- */
  function setLayout(l) {
    cw.dataset.layout = l;
    tabsEl.setAttribute('aria-orientation', l === 'side' ? 'vertical' : 'horizontal');
    $$('[data-act="layout"] .lbl').forEach(function (s) { s.textContent = l === 'side' ? 'Tabs on top' : 'Tabs on the left'; });
  }
  function toggleLayout() {
    userLayout = cw.dataset.layout === 'side' ? 'top' : 'side';
    if (userLayout === 'top') delete cw.dataset.folded;
    setLayout(userLayout); say(userLayout === 'top' ? 'Tabs across the top' : 'Tabs down the left');
  }
  function toggleFold() {
    if (cw.dataset.layout === 'top') return;
    if (cw.dataset.folded != null) { delete cw.dataset.folded; say('Sidebar shown'); var f = $('[data-act="fold"]', cw); if (f) f.focus(); }
    else { cw.dataset.folded = ''; say('Sidebar hidden. Press ⌘S or the sidebar button to bring it back.'); $('#cw-unfold button').focus(); }
  }
  if (narrow.addEventListener) narrow.addEventListener('change', function () { if (!userLayout) setLayout(narrow.matches ? 'top' : 'side'); });

  /* ---------- buttons ---------- */
  function act(a) {
    if (a === 'find') openPalette('');
    else if (a === 'hide') { hiding ? stopHide() : startHide(); }
    else if (a === 'layout') toggleLayout();
    else if (a === 'split') toggleSplit();
    else if (a === 'fold') toggleFold();
    else if (a === 'reset') { reset(); say('Demo reset'); }
  }
  document.addEventListener('click', function (e) {
    var b = e.target.closest('[data-act]'); if (b) act(b.dataset.act);
  });
  $$('[data-act="find"]').forEach(function (h) { h.setAttribute('aria-haspopup', 'dialog'); h.setAttribute('aria-expanded', 'false'); });

  /* ---------- keys ---------- */
  var over = false;
  cw.addEventListener('pointerenter', function () { over = true; });
  cw.addEventListener('pointerleave', function () { over = false; });
  document.addEventListener('keydown', function (e) {
    var mod = isMac ? e.metaKey : e.ctrlKey;
    var key = (e.key || '').toLowerCase();
    var inDemo = embed || over || cw.contains(document.activeElement) || !!(document.activeElement && document.activeElement.closest && document.activeElement.closest('.demo'));
    if (mod && !e.shiftKey && !e.altKey && key === 'k') {
      e.preventDefault();
      var r = cw.getBoundingClientRect();
      if (r.bottom < 0 || r.top > window.innerHeight) cw.scrollIntoView({ block: 'center', behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' });
      openPalette('');
      return;
    }
    if (!inDemo) return;
    var code = e.code || '';
    if (mod && !e.shiftKey && key === 'l') { e.preventDefault(); var t = current(); openPalette(t.query || t.host, true); }
    else if (mod && !e.shiftKey && key === 't') { e.preventDefault(); openPalette(''); }
    else if (mod && e.shiftKey && key === 'h') { e.preventDefault(); hiding ? stopHide() : startHide(); }
    else if (mod && e.shiftKey && key === 's') { e.preventDefault(); toggleLayout(); }
    else if (mod && !e.shiftKey && key === 's') { e.preventDefault(); toggleFold(); }
    else if (mod && e.shiftKey && key === 'd') { e.preventDefault(); toggleSplit(); }
    else if (e.ctrlKey && !e.metaKey && /^Digit[1-3]$/.test(code)) { e.preventDefault(); switchSpace(S.order[+code.slice(5) - 1], cw.contains(document.activeElement)); }
    else if (e.key === 'Escape' && hiding) { e.preventDefault(); stopHide(); say('Stopped hiding'); }
  });

  /* ---------- the homepage's cue: tell the parent once ---------- */
  if (embed && window.parent !== window) {
    var told = false;
    var tell = function () {
      if (told) return; told = true;
      try { window.parent.postMessage({ type: 'copper-demo-click' }, '*'); } catch (e) {}
      document.removeEventListener('pointerdown', tell, true); document.removeEventListener('keydown', tell, true);
    };
    document.addEventListener('pointerdown', tell, true);
    document.addEventListener('keydown', tell, true);
  }

  function reset() {
    S = fresh(); space = 'copper'; hidden = {}; userLayout = null; cookieOut = false;
    if (hiding) stopHide(); hiding = false; toast.hidden = true; closePalette(false);
    delete cw.dataset.folded;
    setLayout(narrow.matches ? 'top' : 'side');
    renderStrip(); renderSide(); renderPage();
  }
  reset();
  // deep links for screenshots and QA: try/#kiln, try/?embed#ledger&hide
  location.hash.slice(1).split('&').forEach(function (k) { if (find(k)) select(k); else if (/^(hide|split|find|layout|fold)$/.test(k)) act(k); });
})();
