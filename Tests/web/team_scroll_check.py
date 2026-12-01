#!/usr/bin/env python3
"""T1130160620 戰情卡不自己跳；T1130161110 手機字幕換行、讓開麥克風；T1201093247 手機方案 A 小標籤：重畫時用 sid 對回原本看的那一列；碰過 15 秒內順序凍住、過了照新順序。無頭 Chrome。"""
import functools, http.server, json, os, shutil, subprocess, sys, tempfile, threading
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
WEB = os.path.abspath(os.path.join(os.path.dirname(__file__), "../../Engine/windows/Orbit42.Engine.Win/Board/Web"))
JS = """<script type=module>
window.webkit = { messageHandlers: { sphere: { postMessage: () => {} } } };
setTimeout(() => { const o = {}; try {
  const ids = Array.from({ length: 12 }, (_, k) => "s" + k);
  const team = order => order.map(s => ({ name: s, doing: "做事", status: "需要你", progress: 50, sessionId: s }));
  const base = { five_hour: 1, seven_day: 2, sessions: 12, runs: [] };
  const rows = () => [...document.querySelectorAll("#teamRows .trow")].map(r => r.dataset.sid);
  const sc = document.getElementById("cardTeam"), off = sid => { let y = 0; for (let e = document.querySelector(`#teamRows .trow[data-sid="${sid}"]`); e && e !== sc; e = e.offsetParent) y += e.offsetTop; return y - sc.scrollTop; };
  // T1201093247 手機方案 A：戰情／外環預設收起、上方小標籤；點標籤展開
  const chip = id => document.querySelector(`#pchips .pchip[data-p="${id}"]`), isOff = id => document.getElementById(id).classList.contains("off");
  if (chip("cardTeam")) { o.chipsClosed = isOff("cardTeam") && isOff("cardSys"); chip("cardTeam").click(); o.chipOpens = !isOff("cardTeam") && chip("cardTeam").classList.contains("on"); }
  window.karaUpdate({ ...base, team: team(ids), disks: [{ name: "內建", freeGB: 25, used: 91 }] });
  if (chip("cardTeam")) { o.chipText = chip("cardTeam").textContent + "|" + chip("cardSys").textContent; o.chipHot = chip("cardTeam").classList.contains("hot") && chip("cardSys").classList.contains("hot"); }
  o.scrollable = sc.scrollHeight > sc.clientHeight + 20;
  sc.scrollTop = document.querySelector('#teamRows .trow[data-sid="s5"]').offsetTop - document.getElementById("teamRows").offsetTop + 30;
  const before = off("s5");
  // 沒碰：新順序（s0..s3 搬到最後）照套用，但 s5 留在原位
  window.karaUpdate({ ...base, team: team([...ids.slice(4), ...ids.slice(0, 4)]) });
  o.newOrder = rows()[0] === "s4"; o.anchorDrift = Math.round(Math.abs(off("s5") - before));
  // 碰過：15 秒內再換順序 ⇒ 列順序不變；新來的接最後
  window.karaTeamHold.touch(); const held = rows();
  window.karaUpdate({ ...base, team: team(["s11", "new", ...ids.slice(0, 11)]) });
  const now = rows(); o.frozen = JSON.stringify(now.slice(0, held.length).filter(s => s !== "new")) === JSON.stringify(held.filter(s => now.includes(s))) && now[now.length - 1] === "new";
  // 過了 15 秒 ⇒ 照新順序
  window.karaTeamHold.touch(Date.now() - window.karaTeamHold.ms - 1);
  window.karaUpdate({ ...base, team: team(["s11", "new", ...ids.slice(0, 11)]) });
  o.released = rows()[0] === "s11";
  // 捲在最上面：留在最上面
  sc.scrollTop = 0; window.karaUpdate({ ...base, team: team(ids) }); o.topStays = sc.scrollTop === 0;
  // T1130161110 手機字幕：長句換行、右邊讓開 App 的麥克風（84px）
  const cap = document.getElementById("caption"), ct = document.getElementById("capText");
  ct.textContent = "這個 session 是 Mac 終端機裡開的，不是 Orbit42 衛星；要在手機看請到 Mac 打開手機可以看視窗";
  if (chip("cardTeam")) { chip("cardSys").click(); const sysOpen = !isOff("cardSys"); chip("cardSys").click(); o.chipToggle = sysOpen && isOff("cardSys");
    const b = chip("cardTeam").getBoundingClientRect(), t = document.getElementById("tools").getBoundingClientRect(); o.chipBelowTools = b.top >= t.bottom; }
  o.capRight = cap.getBoundingClientRect().right <= innerWidth - 80; o.capWrap = ct.getBoundingClientRect().height > 30;
} catch (e) { o.err = e.stack; } fetch("/result", { method: "POST", body: JSON.stringify(o) }); }, 2500);
</script>"""
tmp = tempfile.mkdtemp(prefix="teamscroll-"); shutil.copytree(WEB, tmp + "/w")
with open(tmp + "/w/sphere.html", "a", encoding="utf-8") as f: f.write(JS)
got, done = [], threading.Event()


class H(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *x): pass

    def do_POST(self):
        got.append(json.loads(self.rfile.read(int(self.headers["Content-Length"])))); done.set(); self.send_response(204); self.end_headers()


srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(H, directory=tmp + "/w")); threading.Thread(target=srv.serve_forever, daemon=True).start()
bad = 0
base_want = dict(scrollable=True, newOrder=True, anchorDrift=0, frozen=True, released=True, topStays=True)
for q, size in (("orbit=1", "1440,900"), ("orbit=1&phone=1", "393,852")):
    want = dict(base_want, **({"capRight": True, "capWrap": True, "chipsClosed": True, "chipOpens": True, "chipText": "戰情 12 · 等你 12|外環 · 91%", "chipHot": True, "chipToggle": True, "chipBelowTools": True} if "phone" in q else {}))
    got.clear(); done.clear()
    p = subprocess.Popen([CHROME, "--headless=new", "--no-first-run", "--remote-debugging-port=0", "--enable-unsafe-swiftshader", f"--user-data-dir={tmp}/r", f"--window-size={size}", f"http://127.0.0.1:{srv.server_port}/sphere.html?{q}"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    done.wait(40); p.terminate(); p.wait(20)
    r = got[0] if got else {"err": "沒跑完"}; miss = {k: (v, r.get(k)) for k, v in want.items() if r.get(k) != v}
    bad += bool(miss or r.get("err")); print(q, size, "通過" if not miss and not r.get("err") else f"失敗 {miss} {r.get('err', '')}")
srv.shutdown(); shutil.rmtree(tmp, ignore_errors=True); sys.exit(bad)
