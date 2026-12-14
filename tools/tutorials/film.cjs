// Films Sang's portal (preview mode) step by step for the tutorial videos.
// Each step: English narration (say), Vietnamese caption (vi), and 1–2 screenshots:
//   tap step  -> frame A (with a pink tap ring on the target), then the result (frame B)
//   look step -> one frame, optionally zoomed on an element (focus)
// Writes shots/*.jpg + manifest.json for render.py.
const { chromium } = require('playwright');
const fs = require('fs');
const OUT = process.argv[2];
const ONLY = process.argv[3];
const URL = 'http://localhost:8765/portal/?demo&film';
const NOW = new Date('2026-12-15T08:05:00-08:00');   // a Tuesday morning before her first client
fs.mkdirSync(`${OUT}/shots`, { recursive: true });

const VIDEOS = [
  { id: 'today', en: 'Your Today screen', vi: 'Màn hình Hôm nay', steps: [
    { say: "Hi Sang! This is your salon app. Let's take a quick look around.", vi: 'Chào chị Sang! Đây là ứng dụng tiệm nail của chị. Mình cùng xem qua nha!', look: 'full' },
    { say: 'Every morning, open the app. The Today screen shows who is coming in today.', vi: 'Mỗi sáng, chị mở ứng dụng. Màn hình “Today” cho biết hôm nay có khách nào.', look: '.p-hello' },
    { say: 'Each card is one client. The time, the name, and the service.', vi: 'Mỗi thẻ là một khách: giờ hẹn, tên, và dịch vụ.', look: '.p-appt >> nth=0' },
    { say: 'Tap the phone to call her, or the envelope to send a text.', vi: 'Bấm hình điện thoại để gọi, hoặc hình phong bì để nhắn tin.', look: '.p-appt >> nth=0 >> .p-act', ring: true },
    { say: 'This green tag means the client booked on your website, all by herself.', vi: 'Nhãn xanh này nghĩa là khách tự đặt hẹn trên trang web của chị.', look: '.p-tags i.web >> nth=0', ring: true },
    { say: 'At the bottom are your sections. Today, Calendar, Clients, Taxes, Supplies, and Settings. Just tap one to go there.', vi: 'Ở dưới cùng là các mục: Hôm nay, Lịch, Khách, Thuế, Vật dụng và Cài đặt. Chị chỉ cần bấm vào.', look: '.p-tabs', ring: true },
    { say: 'When someone books online, your phone will ding. And your clients get their reminder texts, all by themselves.', vi: 'Khi có khách đặt hẹn online, điện thoại chị sẽ báo. Khách cũng tự động nhận tin nhắn nhắc hẹn.', look: 'full' },
    { say: "That's it! Easy, right? You've got this, Sang.", vi: 'Vậy thôi! Dễ mà, phải hông? Chị làm được mà!', outro: true },
  ]},
  { id: 'new-appointment', en: 'Add an appointment', vi: 'Thêm lịch hẹn', steps: [
    { say: 'When a client calls or texts you, here is how to put her in.', vi: 'Khi khách gọi hoặc nhắn tin, đây là cách ghi lịch hẹn.', look: 'full' },
    { say: 'Tap the big pink plus button.', vi: 'Bấm nút dấu cộng màu hồng.', tap: '#fab' },
    { say: "Type the client's name and her mobile number. The number lets the app text her a reminder.", vi: 'Nhập tên và số điện thoại của khách. Có số điện thoại thì ứng dụng mới nhắn tin nhắc hẹn được.',
      act: async p => { await p.fill('#apptForm [name=name]', 'Lan Pham'); await p.fill('#apptForm [name=phone]', '(541) 555-0187'); await p.locator('#apptForm [name=name]').blur(); },
      look: '#apptForm [name=phone]', lookTop: '#apptForm [name=name]' },
    { say: 'Pick the service.', vi: 'Chọn dịch vụ.', act: async p => { await p.selectOption('#apptForm [name=service]', { label: await optLabel(p, '#apptForm [name=service]', 'Gel Manicure') }); }, look: '#apptForm [name=service]', ring: true },
    { say: 'Doing her hands and her feet? Add the second service here. The time adds up by itself.', vi: 'Làm cả tay và chân? Thêm dịch vụ thứ hai ở đây. Thời gian sẽ tự cộng lại.',
      act: async p => { await p.selectOption('#more', { label: await optLabel(p, '#more', 'Spa Pedicure') }); }, look: '#extras', ring: true },
    { say: 'Choose the day and the time.', vi: 'Chọn ngày và giờ.', act: async p => { await p.fill('#apptForm [name=day]', '2026-12-15'); await p.fill('#apptForm [name=time]', '13:00'); await p.locator('#apptForm [name=time]').dispatchEvent('change'); await p.locator('#apptForm [name=time]').blur(); await p.waitForTimeout(400); }, look: '#apptForm [name=time]', ring: true },
    { say: "If that time is already taken, the app stops you, and shows you the next free time.", vi: 'Nếu giờ đó đã có khách, ứng dụng sẽ báo, và gợi ý giờ trống kế tiếp.', look: '#warn', ring: true },
    { say: 'Tap it, and the time is fixed for you.', vi: 'Bấm vào đó, giờ hẹn sẽ được sửa giùm chị.', tap: '#useNext' },
    { say: 'Now tap Save. The client gets a confirmation text, and a reminder before her visit.', vi: 'Giờ bấm “Save” (Lưu). Khách sẽ nhận tin xác nhận, và tin nhắc trước giờ hẹn.', tap: '#apptForm button[type=submit]', after: 'full' },
    { say: 'To change or cancel an appointment, just tap it.', vi: 'Muốn đổi hoặc hủy hẹn, chị chỉ cần bấm vào lịch hẹn đó.', tap: '.p-appt >> nth=0', after: 'full' },
    { say: "That's it! You've got this, Sang.", vi: 'Vậy thôi! Chị làm được mà!', outro: true },
  ]},
  { id: 'calendar-time-off', en: 'Calendar and time off', vi: 'Lịch và ngày nghỉ', steps: [
    { say: 'The Calendar lets you see any day you want.', vi: 'Mục “Calendar” (Lịch) cho chị xem bất kỳ ngày nào.', tap: '.p-tabs button[data-view=calendar]', after: 'full' },
    { say: 'Swipe the days along the top, and tap one. A pink number shows how many clients you have that day.', vi: 'Vuốt các ngày ở trên rồi bấm chọn. Số màu hồng là số khách trong ngày đó.', tap: '[data-day="2026-12-16"]', after: 'full' },
    { say: 'To look further ahead, use Jump to a date.', vi: 'Muốn xem xa hơn, dùng ô “Jump to a date” (Chọn ngày).', look: '#jump', ring: true },
    { say: 'Need a break? Tap Time off.', vi: 'Cần nghỉ? Bấm “Time off” (Nghỉ).', tap: '#offHere' },
    { say: 'Choose all day, the morning, the afternoon, or pick your own times. You can even repeat it every week.', vi: 'Chọn cả ngày, buổi sáng, buổi chiều, hoặc tự chọn giờ. Còn có thể lặp lại mỗi tuần.', act: async p => { await p.locator('#offForm label:has(input[value=pm])').click(); await p.fill('#offForm [name=note]', 'Kids soccer game'); }, look: '.p-when', ring: true },
    { say: "Tap the button at the bottom. Now nobody can book you online during that time.", vi: 'Bấm nút ở dưới. Vậy là không ai đặt hẹn online được trong giờ đó.', tap: '#offForm button[type=submit]', after: 'full' },
    { say: 'Big holidays, like Thanksgiving and Christmas, are already closed for you.', vi: 'Các ngày lễ lớn như Lễ Tạ Ơn và Giáng Sinh đã được đóng sẵn cho chị.', look: 'full' },
    { say: "That's all! Enjoy your time off, Sang.", vi: 'Vậy thôi! Chúc chị nghỉ ngơi vui vẻ!', outro: true },
  ]},
  { id: 'clients', en: 'Your clients', vi: 'Khách hàng của chị', steps: [
    { say: "The Clients section keeps everyone you've seen.", vi: 'Mục “Clients” lưu tất cả khách của chị.', tap: '.p-tabs button[data-view=clients]', after: 'full' },
    { say: 'Search by name, or by phone number.', vi: 'Tìm theo tên hoặc số điện thoại.', look: '.c-search', ring: true },
    { say: "These buttons show who's coming up, who you haven't seen in a while, and birthdays this month.", vi: 'Các nút này cho thấy khách sắp đến, khách lâu chưa gặp, và sinh nhật trong tháng.', look: '.c-filters', ring: true },
    { say: 'Tap a client to open her card.', vi: 'Bấm vào khách để mở thẻ khách.', tap: '.c-row >> nth=1' },
    { say: 'Write notes, like her favorite color or nail shape. You can add her birthday too.', vi: 'Ghi chú như màu hoặc dáng móng khách thích. Thêm cả ngày sinh nhật.', act: async p => { await p.fill('#cForm [name=notes]', 'Loves nude pink, almond shape. Likes to chat 💕'); }, look: '#cForm', ring: true },
    { say: 'Tap Add a photo, to save a picture of her nails.', vi: 'Bấm “Add a photo” để lưu hình bộ móng.', look: '#addPh', ring: true },
    { say: 'And Book again fills everything in, for her next visit.', vi: 'Còn nút “Book again” sẽ điền sẵn mọi thứ cho lần hẹn tới.', tap: '#again', after: 'full' },
    { say: "That's it! Your clients will love that you remember them.", vi: 'Vậy thôi! Khách sẽ rất vui vì chị nhớ họ.', outro: true },
  ]},
  { id: 'taxes', en: 'Taxes made easy', vi: 'Thuế thật dễ', steps: [
    { say: 'The Taxes section keeps your receipts, all in one place.', vi: 'Mục “Taxes” (Thuế) giữ tất cả hóa đơn của chị một chỗ.', tap: '.p-tabs button[data-view=taxes]', after: 'full' },
    { say: 'Bought supplies? Tap Add a receipt, and take a picture of it.', vi: 'Mua đồ? Bấm “Add a receipt” rồi chụp hình hóa đơn.', tap: '#addReceipt', photo: true },
    { say: 'Type how much, and what it was for. Then save it.', vi: 'Ghi số tiền và mua gì, rồi bấm Lưu.', act: async p => { await p.fill('#recForm [name=amount]', '45.49'); await p.fill('#recForm [name=note]', 'Top coat, dip liquid, files'); }, look: '#recForm [name=amount]', lookTop: '#recForm [name=amount]' },
    { say: 'For things without a receipt, like rent paid with a check, write a note.', vi: 'Khoản nào không có hóa đơn, như tiền thuê trả bằng check, thì ghi chú lại.', pre: async p => { await p.locator('#recForm button[type=submit]').click(); await p.waitForTimeout(700); }, look: '#addNote', ring: true },
    { say: 'Here you can see your visits, your clients, and the money in and out this year.', vi: 'Ở đây chị thấy số lượt khách, số khách, tiền thu và tiền chi trong năm.', look: '.b-tiles', lookTop: '.b-tiles' },
    { say: 'At tax time, tap Print for my tax guy. Everything goes onto one page for him.', vi: 'Tới mùa thuế, bấm “Print for my tax guy”. Mọi thứ nằm gọn cho người làm thuế.', look: '#print', ring: true },
    { say: "That's it! No more shoebox full of receipts.", vi: 'Vậy thôi! Không còn hộp giấy hóa đơn lộn xộn nữa.', outro: true },
  ]},
  { id: 'supplies', en: 'Your supplies', vi: 'Vật dụng của chị', steps: [
    { say: 'Supplies helps you know when to buy more.', vi: 'Mục “Supplies” giúp chị biết khi nào cần mua thêm.', tap: '.p-tabs button[data-view=supplies]', after: 'full' },
    { say: 'Tap Add a supply. Type the name, how many you have, and the price.', vi: 'Bấm “Add a supply”. Nhập tên, số lượng đang có, và giá.', tap: '#addSup', after: 'full', act: async p => { const f = p.locator('#sheetCard form'); await f.locator('input').first().fill('OPI Bubble Bath'); await f.locator('input[name=price], input[placeholder="$0.00"]').first().fill('11.50').catch(() => {}); await f.locator('input').first().blur(); } },
    { say: 'When you finish one, tap Used one.', vi: 'Khi dùng hết một món, bấm “Used one”.', pre: async p => { await p.locator('[data-close] >> nth=-1').click().catch(() => {}); await p.keyboard.press('Escape'); await p.waitForTimeout(500); }, tap: 'button:has-text("Used one") >> nth=0', after: 'same' },
    { say: 'When you buy more, tap Bought more.', vi: 'Khi mua thêm, bấm “Bought more”.', look: 'button:has-text("Bought more") >> nth=0', ring: true },
    { say: "The app learns how fast you use things, and tells you when it's time to buy.", vi: 'Ứng dụng sẽ học xem chị dùng nhanh cỡ nào, và nhắc chị khi tới lúc mua.', look: 'text=Time to buy', lookTop: 'text=Time to buy' },
    { say: 'Start with just a few things you use the most. That is all!', vi: 'Bắt đầu với vài món chị hay dùng nhất. Vậy thôi!', outro: true },
  ]},
];

async function optLabel(p, sel, starts) {
  return p.$eval(sel, (s, st) => [...s.options].find(o => o.textContent.trim().startsWith(st))?.textContent.trim(), starts);
}
async function box(p, sel) {
  const l = p.locator(sel).first();
  await l.scrollIntoViewIfNeeded().catch(() => {});
  await p.waitForTimeout(150);
  return await l.boundingBox();
}

(async () => {
  const b = await chromium.launch();
  const manifest = [];
  for (const v of VIDEOS) {
    if (ONLY && v.id !== ONLY) continue;
    const ctx = await b.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 3, reducedMotion: 'reduce', hasTouch: true, isMobile: true });
    const p = await ctx.newPage();
    p.on('pageerror', e => console.log('ERR', v.id, e.message));
    p.on('dialog', d => d.accept());
    await p.clock.setFixedTime(NOW);
    await p.goto(URL); await p.waitForTimeout(1500);
    await p.addStyleTag({ content: '.p-demo{display:none!important} #toast{transition:none!important} *{caret-color:transparent!important}' });
    let n = 0;
    const shot = async () => { const f = `${v.id}-${String(++n).padStart(2, '0')}.jpg`; await p.screenshot({ path: `${OUT}/shots/${f}`, type: 'jpeg', quality: 92 }); return f; };
    const steps = [];
    for (const st of v.steps) {
      await p.evaluate(() => document.querySelector('#toast')?.classList.remove('on'));
      if (st.pre) await st.pre(p);
      const frames = [];
      if (st.outro) { steps.push({ say: st.say, vi: st.vi, outro: true, frames: [] }); continue; }
      if (st.tap) {
        const r = await box(p, st.tap);
        frames.push({ img: await shot(), ring: r, focus: r });
        if (st.photo) {
          const [fc] = await Promise.all([p.waitForEvent('filechooser'), p.locator(st.tap).first().click()]);
          await fc.setFiles(`${OUT}/receipt.jpg`);
        } else await p.locator(st.tap).first().click();
        await p.waitForTimeout(900);
        if (st.act) await st.act(p);
        if (st.after !== 'none') {
          const top = await p.evaluate(() => { const c = document.querySelector('#sheet:not([hidden]) #sheetCard'); return c ? null : null; });
          frames.push({ img: await shot(), focus: st.after === 'same' ? r : null });
        }
      } else {
        if (st.act) await st.act(p);
        await p.waitForTimeout(500);
        let r = null;
        if (st.look && st.look !== 'full') r = await box(p, st.look);
        let focus = r;
        if (st.lookTop) { const t = await box(p, st.lookTop); if (t && r) focus = { x: 0, y: Math.min(t.y, r.y), width: 390, height: Math.max(t.y + t.height, r.y + r.height) - Math.min(t.y, r.y) }; }
        frames.push({ img: await shot(), ring: st.ring ? r : null, focus });
      }
      steps.push({ say: st.say, vi: st.vi, frames });
    }
    manifest.push({ id: v.id, en: v.en, vi: v.vi, steps });
    await ctx.close();
    console.log('filmed', v.id, n, 'shots');
  }
  const mf = `${OUT}/manifest${ONLY ? '-' + ONLY : ''}.json`;
  fs.writeFileSync(mf, JSON.stringify(manifest, null, 1));
  await b.close();
})();
