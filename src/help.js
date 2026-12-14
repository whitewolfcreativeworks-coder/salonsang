// Help videos: short tutorials for Sang (English voice, Vietnamese captions), made by the tutorial
// renderer from the preview mode. Files live in portal/help/.
export const VIDEOS = [
  { n: 1, id: 'today', en: 'Your Today screen', vi: 'Màn hình Hôm nay', view: 'today' },
  { n: 2, id: 'new-appointment', en: 'Add an appointment', vi: 'Thêm lịch hẹn' },
  { n: 3, id: 'calendar-time-off', en: 'Calendar and time off', vi: 'Lịch và ngày nghỉ', view: 'calendar' },
  { n: 4, id: 'clients', en: 'Your clients', vi: 'Khách hàng của chị', view: 'clients' },
  { n: 5, id: 'taxes', en: 'Taxes made easy', vi: 'Thuế thật dễ', view: 'taxes' },
  { n: 6, id: 'supplies', en: 'Your supplies', vi: 'Vật dụng của chị', view: 'supplies' },
];
const src = v => `help/${v.n}-${v.id}`;

// the small "▶ Video" button at the top right of a screen
export function addHelpButton(m, view, open) {
  const v = VIDEOS.find(x => x.view === view); if (!v || m.querySelector('.p-help')) return;
  const b = document.createElement('button');
  b.type = 'button'; b.className = 'p-help'; b.innerHTML = '▶ <span>Video</span>';
  b.setAttribute('aria-label', `Watch the help video: ${v.en}`);
  b.onclick = () => open(v.id);
  m.prepend(b);
}

// the player sheet: one video on top, all of them listed below
export function helpSheet(openSheet, esc, id = 'today') {
  const cur = VIDEOS.find(v => v.id === id) || VIDEOS[0];
  openSheet(`
    <header class="p-sheet-head"><button class="p-x big" data-close aria-label="Close">×</button>
      <h2><span class="script">Help</span> videos</h2><p class="p-sub">Video hướng dẫn · tap one to watch</p></header>
    <video class="h-video" src="${src(cur)}.mp4" poster="${src(cur)}.jpg" controls playsinline preload="metadata"></video>
    <p class="h-now"><b>${esc(cur.vi)}</b> · ${esc(cur.en)}</p>
    <div class="h-list">${VIDEOS.map(v => `
      <button type="button" class="h-item${v.id === cur.id ? ' on' : ''}" data-v="${v.id}">
        <img src="${src(v)}.jpg" alt=""><span><b>${v.n}. ${esc(v.vi)}</b><small>${esc(v.en)}</small></span><i>${v.id === cur.id ? '▶' : ''}</i>
      </button>`).join('')}</div>`);
  const vid = document.querySelector('#sheetCard .h-video');
  vid.play?.().catch(() => {});                          // starts right away where the phone allows it
  document.querySelectorAll('#sheetCard [data-v]').forEach(b => b.onclick = () => helpSheet(openSheet, esc, b.dataset.v));
}
