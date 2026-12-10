#!/usr/bin/env python3
"""Generate Paper native-app council mockups. Synthetic content only."""
import os

OUT = os.path.dirname(os.path.abspath(__file__))

CSS = r"""
@import url('https://fonts.googleapis.com/css2?family=Inter:wght@400..800&family=Literata:ital,opsz,wght@0,7..72,400..760;1,7..72,400&display=swap');
.wrap{display:flex;flex-direction:column;gap:20px;padding:2px 0 6px}
.row{display:flex;gap:14px;justify-content:center;align-items:flex-start}
.cell{display:flex;flex-direction:column;align-items:center;gap:8px;min-width:0;width:min-content}
.cap{font:500 12px/1.45 var(--font-sans);color:var(--muted-foreground);text-align:center;max-width:540px}
.cap b{color:var(--foreground);font-weight:650}
.dev{background:#0f0f0e;box-shadow:0 0 0 1px rgb(127 127 127/.25),0 8px 24px rgb(0 0 0/.18)}
.ipad{padding:22px;border-radius:40px}.phone{padding:10px;border-radius:48px}
.scr{--bg:#f4f3ef;--panel:#fbfaf7;--ps:#fff;--soft:#efeee9;--hover:#e9e8e3;--sel:#e3e2dd;--ink:#191918;--muted:#74736d;--faint:#9a9992;--line:#deddd7;--signal:#9c4037;--hl:#edd182;--hlink:#232019;
 position:relative;overflow:hidden;display:flex;flex-direction:column;background:var(--bg);color:var(--ink);font-family:Inter,system-ui,sans-serif;-webkit-font-smoothing:antialiased;text-align:left}
.scr.dark{--bg:#151514;--panel:#1c1c1a;--ps:#232321;--soft:#252522;--hover:#2b2b28;--sel:#32322e;--ink:#f1f0eb;--muted:#aaa9a1;--faint:#7d7c75;--line:#353530;--signal:#e69a90;--hl:#5d4f22;--hlink:#f6efd8}
.ipad .scr{border-radius:18px}.phone .scr{border-radius:38px}
.land .scr{width:1133px;height:744px}.port .scr{width:744px;height:1133px}.phone .scr{width:412px;height:915px}
.ic{width:20px;height:20px;fill:none;stroke:currentColor;stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round;flex:none}
.fill{fill:currentColor;stroke:none}
.stb{flex:none;display:flex;align-items:center;justify-content:space-between;font-weight:600;color:var(--ink);background:var(--bar,transparent)}
.ipad .stb{height:24px;padding:0 24px;font-size:12px}
.phone .stb{height:40px;padding:4px 28px 0;font-size:14px}
.stb .r{display:flex;gap:6px;align-items:center}
.bat{width:22px;height:11px;border:1.5px solid currentColor;border-radius:3px;position:relative;opacity:.85}
.bat:after{content:'';position:absolute;inset:1.5px 6px 1.5px 1.5px;background:currentColor;border-radius:1px}
.gbar{flex:none;height:22px;display:grid;place-items:center;background:var(--bar,var(--panel))}
.gbar i{width:110px;height:4px;border-radius:2px;background:var(--ink);opacity:.55}
.body{flex:1;min-height:0;display:flex}
.col{display:flex;flex-direction:column;min-width:0;min-height:0}
.grow{flex:1;min-width:0;min-height:0}
.ovh{overflow:hidden}
.ovh.col>*,.strip>*{flex-shrink:0}
.fm{--h:210;flex:none;display:grid;place-items:center;width:18px;height:18px;border-radius:5px;background:hsl(var(--h) 45% 88%);color:hsl(var(--h) 60% 25%);font-size:8.5px;font-weight:800;text-transform:uppercase;letter-spacing:0}
.dark .fm{background:hsl(var(--h) 25% 28%);color:hsl(var(--h) 45% 82%)}
.fm.lg{width:44px;height:44px;border-radius:10px;font-size:15px}
.fm.md{width:31px;height:31px;border-radius:8px;font-size:12px}
.tb{flex:none;height:54px;display:flex;align-items:center;gap:6px;padding:0 10px 0 16px;border-bottom:1px solid var(--line);background:var(--panel)}
.tb h2{margin:0;font-size:17px;font-weight:750;letter-spacing:-.02em;white-space:nowrap}
.tb .sub{font-size:12px;color:var(--faint);white-space:nowrap}
.sp{flex:1}
.ib{width:36px;height:36px;display:grid;place-items:center;border-radius:9px;color:var(--muted);flex:none}
.ib.on{background:var(--sel);color:var(--ink)}
.chip{display:inline-flex;align-items:center;gap:5px;padding:2px 8px;border-radius:99px;background:var(--soft);color:var(--muted);font-size:10.5px;font-weight:620;white-space:nowrap}
.chip i{width:6px;height:6px;border-radius:50%;background:var(--c,#888)}
.chip.out{background:transparent;border:1px dashed var(--line)}
.sr{position:relative;background:var(--panel);border-bottom:1px solid var(--line)}
.sr.sel{background:var(--sel);box-shadow:inset 3px 0 0 var(--ink)}
.ed{display:grid;grid-template-columns:minmax(0,1fr) 64px;gap:12px;padding:13px 14px 13px 16px}
.ed.nothumb{grid-template-columns:minmax(0,1fr)}
.ss{display:flex;align-items:center;gap:7px;color:var(--muted);font-size:10px;font-weight:720;letter-spacing:.045em;text-transform:uppercase;min-width:0}
.ss .nm{flex:1;min-width:0;overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
.ss time{font-weight:500;letter-spacing:0;text-transform:none;flex:none}
.ss .new{width:7px;height:7px;border-radius:50%;background:var(--signal);flex:none}
.sr h3{margin:5px 0 3px;font-size:15px;line-height:1.3;font-weight:710;letter-spacing:-.012em;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden}
.sr.read h3{color:var(--muted);font-weight:520}
.sr p{margin:0;color:var(--muted);font-size:12.5px;line-height:1.42;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden}
.sm{display:flex;align-items:center;gap:7px;margin-top:7px;color:var(--faint);font-size:11px;white-space:nowrap}
.sm .ic{width:13px;height:13px}
.th{width:64px;height:64px;border-radius:9px;background:linear-gradient(140deg,hsl(var(--h) 32% 74%),hsl(calc(var(--h) + 35) 28% 46%))}
.dark .th{filter:brightness(.8)}
.dn{display:grid;grid-template-columns:7px 18px minmax(0,1fr) auto;gap:9px;align-items:center;height:56px;padding:0 14px}
.dn .dot{width:7px;height:7px;border-radius:50%;background:var(--signal)}
.dn.read .dot{visibility:hidden}
.dn .t{font-size:13.5px;font-weight:650;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;letter-spacing:-.01em}
.dn.read .t{color:var(--muted);font-weight:480}
.dn .s{font-size:11px;color:var(--muted);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;margin-top:2px}
.dn .r{font-size:11px;color:var(--faint);text-align:right}
.cd{padding:18px 20px 20px}
.cd .big{height:168px;border-radius:14px;margin-bottom:14px;background:linear-gradient(140deg,hsl(var(--h) 30% 72%),hsl(calc(var(--h) + 35) 26% 42%))}
.cd h3{font-family:Literata,Georgia,serif;font-size:22px;line-height:1.2;font-weight:620;letter-spacing:-.015em;-webkit-line-clamp:3;margin:8px 0 6px}
.cd p{font-size:14px;-webkit-line-clamp:3}
.swipe{position:relative;overflow:hidden;border-bottom:1px solid var(--line)}
.swipe .acts{position:absolute;inset:0;display:flex;justify-content:flex-start}
.swipe .acts div{display:flex;flex-direction:column;align-items:center;justify-content:center;gap:3px;width:96px;color:#fff;font-size:11px;font-weight:650}
.swipe .sr{transform:translateX(96px);border-bottom:0;box-shadow:-6px 0 12px rgb(0 0 0/.08)}
.sb{background:var(--panel);border-right:1px solid var(--line);overflow:hidden;flex:none}
.sb-h{height:54px;display:flex;align-items:center;gap:4px;padding:0 8px 0 16px}
.wm{font:700 21px/1 Literata,Georgia,serif;letter-spacing:-.03em}
.sb-g{padding:14px 18px 5px;color:var(--faint);font-size:10px;font-weight:750;letter-spacing:.08em;text-transform:uppercase}
.sb-i{display:flex;align-items:center;gap:10px;height:34px;padding:0 10px;margin:0 8px;border-radius:8px;font-size:13.5px;white-space:nowrap}
.sb-i .ic{width:18px;height:18px;color:var(--muted)}
.sb-i.on{background:var(--sel);font-weight:650}
.sb-i .n{margin-left:auto;color:var(--faint);font-size:12px;font-variant-numeric:tabular-nums}
.sb-i.sub{padding-left:22px}
.sb-i .lab{width:8px;height:8px;border-radius:50%;background:var(--c);margin:0 5px}
.rd{background:var(--ps);position:relative}
.art{margin:0 auto}
.byl{display:flex;align-items:center;gap:10px;color:var(--muted);font-size:12px;margin-bottom:18px}
.byl strong{display:block;color:var(--ink);font-size:12px}
.art h1{margin:0 0 16px;font-size:var(--h1,34px);line-height:1.06;letter-spacing:-.038em;font-weight:760;text-wrap:balance}
.lbls{display:flex;gap:6px;margin:0 0 24px;flex-wrap:wrap}
.ct{font-family:Literata,Georgia,serif;font-size:var(--rs,18px);line-height:var(--rl,1.68);color:color-mix(in srgb,var(--ink) 92%,var(--muted));letter-spacing:-.005em}
.ct p{margin:0 0 .95em}
mark.hl{background:var(--hl);color:var(--hlink);border-radius:2px;padding:0 1px}
.ct p.pip{position:relative}
.ct p.pip:before{content:'';position:absolute;left:-16px;top:.3em;bottom:.3em;width:3px;border-radius:2px;background:var(--signal)}
.selt{background:rgb(74 125 230/.28)}
.handle{display:inline-block;width:2px;height:1.2em;background:#4a7de6;vertical-align:-.2em;position:relative}
.handle:after{content:'';position:absolute;left:-5px;width:12px;height:12px;border-radius:50% 50% 50% 0;background:#4a7de6}
.handle.a:after{top:-11px;transform:rotate(135deg)}.handle.b:after{bottom:-11px;transform:rotate(-45deg)}
.pop{position:absolute;display:flex;gap:2px;padding:5px;border-radius:12px;background:#2a2a27;color:#f4f3ef;box-shadow:0 8px 24px rgb(0 0 0/.25);font-size:13px;font-weight:600;z-index:5}
.pop span{padding:8px 11px;border-radius:8px;display:flex;align-items:center;gap:6px;white-space:nowrap}
.pop span.on{background:#45443f}
.pop .ic{width:16px;height:16px}
.mnote{position:absolute;width:196px;padding:10px 12px;border-radius:10px;background:var(--panel);border:1px solid var(--line);font-size:12px;line-height:1.45;color:var(--ink)}
.mnote q{display:block;quotes:none;font:italic 400 11.5px/1.45 Literata,Georgia,serif;color:var(--muted);border-left:2px solid var(--signal);padding-left:8px;margin-bottom:6px}
.mnote small{display:block;color:var(--faint);font-size:10.5px;margin-top:5px}
.pencil{position:absolute;display:flex;gap:4px;padding:6px;border-radius:16px;background:var(--panel);border:1px solid var(--line);box-shadow:0 10px 28px rgb(0 0 0/.14)}
.pencil span{width:40px;height:40px;display:grid;place-items:center;border-radius:11px;color:var(--muted)}
.pencil span.on{background:var(--hl);color:var(--hlink)}
.mp{flex:none;position:relative;display:grid;grid-template-columns:auto minmax(0,1fr) auto;gap:11px;align-items:center;padding:8px 10px 8px 12px;background:var(--panel);border-top:1px solid var(--line)}
.mp .sq{width:38px;height:38px;border-radius:8px;display:grid;place-items:center;color:#fff;font-size:12px;font-weight:800;background:linear-gradient(140deg,#5d8f9a,#2f4f5d)}
.mp strong{display:block;font-size:13px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.mp small{display:block;font-size:11px;color:var(--muted);margin-top:2px;white-space:nowrap}
.mp .ctl{display:flex;align-items:center}
.mp .ctl span{min-width:38px;height:38px;display:grid;place-items:center;font-size:12px;font-weight:700;color:var(--ink)}
.mp .prog{position:absolute;left:0;right:0;top:-1px;height:2px;background:var(--line)}
.mp .prog i{display:block;height:100%;width:38%;background:var(--ink)}
.mp.float{margin:0 10px 8px;border:1px solid var(--line);border-radius:14px;box-shadow:0 6px 18px rgb(0 0 0/.08);overflow:hidden}
.mp.float .prog{top:auto;bottom:0}
.bn{flex:none;height:76px;display:flex;background:var(--panel);border-top:1px solid var(--line);padding-top:10px}
.bn>div{flex:1;display:flex;flex-direction:column;align-items:center;gap:4px;font-size:12px;font-weight:620;color:var(--muted);position:relative}
.bn .pill{width:60px;height:30px;border-radius:15px;display:grid;place-items:center}
.bn .on{color:var(--ink)}.bn .on .pill{background:var(--sel)}
.bn .badge{position:absolute;top:-2px;left:calc(50% + 8px);min-width:16px;height:16px;padding:0 4px;border-radius:8px;background:var(--signal);color:#fff;font-size:10px;font-weight:700;display:grid;place-items:center}
.ab{flex:none;height:60px;display:flex;align-items:center;gap:4px;padding:0 8px 0 20px;background:var(--panel)}
.ab h1{margin:0;font-size:24px;font-weight:760;letter-spacing:-.03em}
.ab .sub{font-size:12.5px;color:var(--faint);margin-left:6px}
.chips{flex:none;display:flex;gap:6px;padding:4px 16px 10px;background:var(--panel);border-bottom:1px solid var(--line);overflow:hidden}
.chips span{padding:6px 12px;border-radius:9px;border:1px solid var(--line);font-size:12.5px;font-weight:600;color:var(--muted);white-space:nowrap}
.chips span.on{background:var(--ink);color:var(--bg);border-color:var(--ink)}
.sec{padding:16px 20px 8px;font-size:11px;font-weight:750;letter-spacing:.08em;text-transform:uppercase;color:var(--faint);display:flex;justify-content:space-between}
.sec a{color:var(--ink);text-transform:none;letter-spacing:0;font-weight:620;font-size:12px}
.bcard{margin:4px 16px 6px;padding:16px 18px;border-radius:16px;background:var(--ps);border:1px solid var(--line)}
.bcard .k{font-size:10px;font-weight:750;letter-spacing:.1em;text-transform:uppercase;color:var(--muted);display:flex;justify-content:space-between}
.bcard h3{margin:8px 0 6px;font-size:19px;line-height:1.2;font-weight:750;letter-spacing:-.025em}
.bcard p{margin:0;font:400 13.5px/1.5 Literata,Georgia,serif;color:var(--muted)}
.bcard .foot{display:flex;gap:6px;margin-top:12px;align-items:center;font-size:11.5px;color:var(--faint)}
.strip{display:flex;gap:10px;padding:2px 16px 4px;overflow:hidden}
.pcard{flex:none;width:250px;padding:13px 14px;border-radius:14px;background:var(--panel);border:1px solid var(--line)}
.pcard h4{margin:0 0 4px;font-size:14.5px;line-height:1.25;font-weight:720;letter-spacing:-.015em}
.pcard p{margin:0;font-size:12px;color:var(--muted);line-height:1.4}
.pcard .m{display:flex;gap:6px;align-items:center;margin-top:9px;font-size:11px;color:var(--faint)}
.pcard .m b{color:var(--signal);font-weight:700}
.stack{display:flex}.stack .fm{width:18px;height:18px;margin-right:-4px;box-shadow:0 0 0 2px var(--panel)}
.pthr{list-style:none;margin:16px 0 0;padding:0;--tt:52px;--tk:22px}
.pthr li{position:relative;display:grid;grid-template-columns:var(--tt) var(--tk) minmax(0,1fr);padding-bottom:15px}
.pthr li:before{content:'';position:absolute;left:calc(var(--tt) + var(--tk)/2);top:6px;bottom:-6px;width:1px;background:var(--line)}
.pthr li:last-child:before{bottom:0}
.pthr time{padding-top:2px;color:var(--muted);font-size:11.5px;text-align:right;font-variant-numeric:tabular-nums}
.pthr .d{justify-self:center;width:9px;height:9px;margin-top:5px;border:1.5px solid var(--ink);border-radius:50%;background:var(--bg);position:relative}
.pthr .new .d{border-color:var(--signal);background:var(--signal)}
.pthr .new time{color:var(--signal);font-weight:700}
.pthr .old .d{border-color:var(--faint)}
.pthr .pub{display:block;color:var(--muted);font-size:12px}
.pthr .tt{display:block;margin-top:1px;font-size:14.5px;line-height:1.35;font-weight:600}
.pthr .old .tt{color:var(--muted);font-weight:400}
.pthr q{display:block;margin-top:5px;quotes:none;color:var(--muted);font:400 14px/1.5 Literata,Georgia,serif}
.ph h2{margin:0 0 6px;font:750 26px/1.1 Inter;letter-spacing:-.03em}
.ph .scope{margin:0;color:var(--muted);font-size:14px;line-height:1.5}
.pq{margin-top:18px;padding:14px 16px;border-radius:12px;background:var(--panel);border:1px solid var(--line)}
.pq h5{margin:0 0 8px;font-size:13px;font-weight:650;display:flex;gap:6px;align-items:center}
.pq div{font-size:13px;padding:7px 0;border-top:1px solid var(--line);color:var(--ink)}
.bdoc{background:var(--ps)}
.bdoc header{border-top:3px solid var(--ink);padding-top:18px;margin-bottom:22px}
.bdoc .ed{display:block;padding:0;color:var(--muted);font-size:11px;font-weight:750;letter-spacing:.1em;text-transform:uppercase}
.bdoc h1{margin:10px 0 8px;font-size:var(--bh,32px);line-height:1.08;letter-spacing:-.035em;font-weight:760}
.bdoc time{color:var(--faint);font-size:12px}
.bdoc .intro{font:400 var(--bi,17px)/1.6 Literata,Georgia,serif;color:var(--muted);margin:0 0 24px}
.bst h2{margin:0 0 10px;font-size:var(--bs,21px);line-height:1.2;letter-spacing:-.025em;font-weight:720}
.bst p{margin:0 0 10px;font:400 var(--bp,15.5px)/1.62 Literata,Georgia,serif;color:color-mix(in srgb,var(--ink) 85%,var(--muted))}
.bst{margin-bottom:26px}
.srcs{display:flex;flex-wrap:wrap;gap:6px}
.srcs span{display:inline-flex;gap:6px;align-items:center;padding:4px 9px 4px 5px;border:1px solid var(--line);border-radius:8px;font-size:11.5px;color:var(--muted);background:var(--panel)}
.fb{display:flex;align-items:center;gap:6px;font-size:12px;color:var(--muted)}
.fb span{padding:7px 11px;border:1px solid var(--line);border-radius:9px;font-weight:620;background:var(--panel);color:var(--muted)}
.fb span.on{background:var(--ink);color:var(--bg);border-color:var(--ink)}
.bl button{all:unset;display:grid;grid-template-columns:1fr auto;gap:5px 10px;padding:15px 18px;border-bottom:1px solid var(--line);width:calc(100% - 36px)}
.bl .kd{color:var(--muted);font-size:10px;font-weight:750;letter-spacing:.08em;text-transform:uppercase}
.bl strong{grid-column:1/-1;font-size:14.5px;line-height:1.3;font-weight:680}
.bl time{color:var(--faint);font-size:10.5px;text-align:right}
.bl .on{background:var(--sel);box-shadow:inset 3px 0 0 var(--ink)}
.bl .unr strong:before{content:'';display:inline-block;width:7px;height:7px;border-radius:50%;background:var(--signal);margin-right:7px;vertical-align:2px}
.gen{margin:12px 16px;padding:12px 14px;border-radius:12px;border:1px solid var(--line);background:var(--ps);font-size:12.5px;color:var(--muted)}
.gen b{color:var(--ink);font-weight:650}
.gen .bar{height:4px;border-radius:2px;background:var(--soft);margin-top:9px;overflow:hidden}.gen .bar i{display:block;width:55%;height:100%;background:var(--ink)}
.btn{display:inline-flex;align-items:center;gap:6px;padding:8px 13px;border-radius:9px;background:var(--ink);color:var(--bg);font-size:12.5px;font-weight:650;white-space:nowrap}
.btn.ghost{background:var(--panel);color:var(--ink);border:1px solid var(--line)}
.off{flex:none;display:flex;align-items:center;gap:8px;height:30px;padding:0 16px;background:var(--soft);color:var(--muted);font-size:12px;border-bottom:1px solid var(--line)}
.off b{color:var(--ink);font-weight:650}
.off .q{margin-left:auto;display:flex;align-items:center;gap:5px;padding:2px 8px;border-radius:99px;background:var(--ink);color:var(--bg);font-size:11px;font-weight:650}
.dim{opacity:.45}
.ttab{position:absolute;top:34px;left:50%;transform:translateX(-50%);display:flex;gap:2px;padding:4px;border-radius:99px;background:color-mix(in srgb,var(--panel) 88%,transparent);border:1px solid var(--line);box-shadow:0 6px 18px rgb(0 0 0/.08);font-size:13px;font-weight:620;color:var(--muted);z-index:4}
.ttab span{padding:7px 14px;border-radius:99px}
.ttab span.on{background:var(--ink);color:var(--bg)}
.sheet{position:absolute;left:0;right:0;bottom:0;background:var(--ps);border-radius:24px 24px 0 0;box-shadow:0 -10px 34px rgb(0 0 0/.16);z-index:6}
.sheet .grab{width:36px;height:4px;border-radius:2px;background:var(--line);margin:10px auto 6px}
.scrim{position:absolute;inset:0;background:rgb(0 0 0/.28);z-index:5}
.btb{flex:none;display:flex;align-items:center;justify-content:space-around;height:58px;background:var(--panel);border-top:1px solid var(--line);color:var(--muted)}
.btb span{display:grid;place-items:center;width:44px;height:44px;border-radius:12px}
.btb span.on{color:var(--ink);background:var(--sel)}
.fab{position:absolute;right:16px;display:flex;align-items:center;gap:8px;padding:0 18px;height:52px;border-radius:16px;background:var(--ink);color:var(--bg);font-size:14px;font-weight:650;box-shadow:0 8px 20px rgb(0 0 0/.18);z-index:3}
.drawer{position:absolute;top:0;bottom:0;left:0;width:300px;background:var(--panel);z-index:6;box-shadow:12px 0 30px rgb(0 0 0/.18)}
"""

ICONS = {
 'back':'<path d="M15 5l-7 7 7 7"/>',
 'search':'<circle cx="11" cy="11" r="6.5"/><path d="M16 16l4.5 4.5"/>',
 'star':'<path d="M12 3.5l2.6 5.4 5.9.8-4.3 4.1 1 5.8L12 16.8 6.8 19.6l1-5.8L3.5 9.7l5.9-.8z"/>',
 'share':'<path d="M12 15V4M8 8l4-4 4 4"/><path d="M6 12v7h12v-7"/>',
 'tag':'<path d="M3.5 12.5V4.5h8l9 9-8 8z"/><circle cx="8" cy="9" r="1.3"/>',
 'hl':'<path d="M5 19l3-1 10-10-2-2L6 16z"/><path d="M14 6l4 4"/><path d="M4 21h8"/>',
 'spark':'<path d="M12 3l1.8 5.2L19 10l-5.2 1.8L12 17l-1.8-5.2L5 10l5.2-1.8z"/>',
 'play':'<path class="fill" d="M8 5v14l11-7z"/>',
 'pause':'<path class="fill" d="M7 5h3.5v14H7zM13.5 5H17v14h-3.5z"/>',
 'dl':'<path d="M12 4v11M7 10l5 5 5-5"/><path d="M5 20h14"/>',
 'cloudoff':'<path d="M3 3l18 18"/><path d="M8.5 7.6A6 6 0 0 1 17.6 11 4 4 0 0 1 19 18.3M16 18H7a4.5 4.5 0 0 1-1.6-8.7"/>',
 'more':'<circle class="fill" cx="5" cy="12" r="1.7"/><circle class="fill" cx="12" cy="12" r="1.7"/><circle class="fill" cx="19" cy="12" r="1.7"/>',
 'sidebar':'<rect x="3.5" y="5" width="17" height="14" rx="2.5"/><path d="M9.5 5v14"/>',
 'filter':'<path d="M4 6h16M7 12h10M10 18h4"/>',
 'today':'<path d="M4 11l8-6 8 6v8h-5v-5H9v5H4z"/>',
 'pulse':'<path d="M3 12h4l2-6 4 12 2-6h6"/>',
 'brief':'<rect x="4" y="5" width="16" height="14" rx="2"/><path d="M8 9h8M8 12h8M8 15h5"/>',
 'lib':'<path d="M5 4v16M10 4v16M14.5 5l4.5 14.5"/>',
 'note':'<path d="M5 4h14v11l-5 5H5z"/><path d="M14 20v-5h5"/>',
 'check':'<path d="M5 12l4.5 4.5L19 7"/>',
 'folder':'<path d="M3.5 7v11.5h17V8.5H11L9 6H3.5z"/>',
 'inbox':'<path d="M4 13l2.5-7h11L20 13v6H4z"/><path d="M4 13h5l1 2h4l1-2h5"/>',
 'sync':'<path d="M20 12a8 8 0 0 1-14 5.3M4 12a8 8 0 0 1 14-5.3"/><path d="M18 3v4h-4M6 21v-4h4"/>',
 'eraser':'<path d="M8 20h12M4.5 15.5l9-9 5 5-6.5 6.5H8z"/>',
 'plus':'<path d="M12 5v14M5 12h14"/>',
 'chev':'<path d="M9 5l7 7-7 7"/>',
 'chevd':'<path d="M6 9l6 6 6-6"/>',
 'menu':'<path d="M4 7h16M4 12h16M4 17h16"/>',
 'copy':'<rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V5a1 1 0 0 0-1-1H5a1 1 0 0 0-1 1v10a1 1 0 0 0 1 1h3"/>',
 'pointer':'<path d="M6 4l12 7-5.5 1.5L10 18z"/>',
 'focus':'<path d="M4 9V4h5M15 4h5v5M20 15v5h-5M9 20H4v-5"/>',
 'phones':'<path d="M4 15v-3a8 8 0 0 1 16 0v3"/><rect x="3.5" y="14" width="4" height="6" rx="1.5"/><rect x="16.5" y="14" width="4" height="6" rx="1.5"/>',
 'wifi':'<path d="M2.5 9a14 14 0 0 1 19 0M5.5 12.5a9.5 9.5 0 0 1 13 0M8.5 16a5 5 0 0 1 7 0"/><circle class="fill" cx="12" cy="19" r="1.2"/>',
 'sig':'<path class="fill" d="M3 20h3v-4H3zM8 20h3v-8H8zM13 20h3V8h-3zM18 20h3V4h-3z"/>',
}

def ic(n, s=20, style=''):
    return f'<svg class="ic" viewBox="0 0 24 24" width="{s}" height="{s}" style="width:{s}px;height:{s}px;{style}">{ICONS[n]}</svg>'

FEEDS = {
 'HW': ('Harbor Weekly', 205), 'TO': ('The Overlook', 25), 'FN': ('Field Notes', 140),
 'SN': ('Signal & Noise', 280), 'LT': ('Low Tide Radio', 190), 'GR': ('Grid Report', 45),
 'OS': ('Open Shelf', 330), 'CB': ('City Bench', 100),
}
def fm(code, cls=''):
    return f'<span class="fm {cls}" style="--h:{FEEDS[code][1]}">{code}</span>'

LABELS = {'Research': '#5b7fbf', 'Read later': '#c99a2e', 'Climate desk': '#5a9a6e'}
def chip(name, out=False):
    if out: return f'<span class="chip out">{ic("plus",11)}Label</span>'
    return f'<span class="chip" style="--c:{LABELS[name]}"><i></i>{name}</span>'

S = [
 dict(f='HW', t='What a 40-year tide record says about the harbor wall', e='The gauge at Pier 3 has logged every high tide since 1986. Read together, the numbers make a quieter case than either side of the council fight.', time='38m', mins=12, labels=['Research'], new=True, off=True),
 dict(f='TO', t='Council delays the river crossing vote again', e='A procedural motion pushed the decision to January, the third delay this year. Members cited the unfinished flood study.', time='1h', mins=5, new=True, off=True),
 dict(f='LT', t='Episode 88: The people who still fix radios', e='A repair shop on Dock Street, a box of valves and forty years of customers who refuse to upgrade.', time='2h', mins=42, audio=True, off=True),
 dict(f='GR', t='The quiet math behind the heat-pump subsidy', e='Grants open on Monday. The household cap looks generous until you run it against installer quotes from last winter.', time='3h', mins=9, labels=['Climate desk'], off=True),
 dict(f='SN', t='Why offline-first apps keep reinventing the same queue', e='Every sync engine eventually grows an outbox, a cursor and a conflict screen nobody wants to design.', time='5h', mins=14, labels=['Read later']),
 dict(f='FN', t='Notes from a week without a smartphone', e='Day three was the hardest. By day six I had started carrying a paper map and a notebook again.', time='6h', mins=7, read=True),
 dict(f='OS', t='A library that lends tools, not books', e='Drills, ladders and a tile saw with a waiting list. The branch now circulates more hardware than fiction.', time='8h', mins=6, read=True),
 dict(f='CB', t='Bus lanes on Market Street, six months in', e='Journey times fell on two routes and rose on one. Shop owners are split down the middle.', time='9h', mins=8, read=True),
 dict(f='HW', t='Tide tables for the week of 14 December', e='King tides return Tuesday and Wednesday mornings.', time='11h', mins=2, read=True),
 dict(f='GR', t='Substation upgrade finishes two months early', e='The new transformers went live overnight without a single planned outage.', time='12h', mins=4, read=True),
 dict(f='SN', t='The case for boring sync protocols', e='Cursor, delta, replay. Repeat.', time='1d', mins=10, read=True),
 dict(f='TO', t='Letters: readers on the ferry timetable', e='Twelve letters, one consensus: the 7:40 is always late.', time='1d', mins=3, read=True),
]

def row_ed(s, sel=False, thumb=True, labels=True):
    cls = 'sr ed' + (' read' if s.get('read') else '') + (' sel' if sel else '') + ('' if thumb else ' nothumb')
    name = FEEDS[s['f']][0]
    meta = [f'<span>{s["mins"]} min</span>']
    if s.get('audio'): meta = [ic('phones', 13), f'<span>{s["mins"]} min</span>']
    if labels: meta += [chip(l) for l in s.get('labels', [])]
    if s.get('off'): meta.append(f'<span style="margin-left:auto;display:flex;color:var(--faint)">{ic("dl",13)}</span>')
    th = f'<div class="th" style="--h:{FEEDS[s["f"]][1]}"></div>' if thumb else ''
    newdot = '<i class="new"></i>' if s.get('new') else ''
    return f'''<div class="{cls}"><div style="min-width:0"><div class="ss">{newdot}{fm(s["f"])}<span class="nm">{name}</span><time>{s["time"]}</time></div>
<h3>{s["t"]}</h3><p>{s["e"]}</p><div class="sm">{"".join(meta)}</div></div>{th}</div>'''

def row_dn(s, sel=False):
    cls = 'sr dn' + (' read' if s.get('read') else '') + (' sel' if sel else '')
    return f'''<div class="{cls}"><i class="dot"></i>{fm(s["f"])}<div style="min-width:0"><div class="t">{s["t"]}</div><div class="s">{FEEDS[s["f"]][0]} · {s["mins"]} min</div></div><div class="r">{s["time"]}</div></div>'''

def row_cd(s):
    return f'''<div class="sr cd"><div class="big" style="--h:{FEEDS[s["f"]][1]}"></div><div class="ss">{fm(s["f"])}<span class="nm">{FEEDS[s["f"]][0]}</span><time>{s["time"]}</time></div>
<h3>{s["t"]}</h3><p>{s["e"]}</p><div class="sm"><span>{s["mins"]} min read</span>{"".join(chip(l) for l in s.get("labels",[]))}</div></div>'''

def swiped(s, kind='ed'):
    inner = row_ed(s, thumb=False) if kind == 'ed' else row_dn(s)
    return f'''<div class="swipe"><div class="acts"><div style="background:#3f6f55">{ic("check",20)}Read</div></div>{inner}</div>'''

def st_ipad(time='9:41', bar=''):
    return f'<div class="stb" style="{bar}"><span>{time}&nbsp;&nbsp;Thu 10 Dec</span><span class="r">{ic("wifi",16)}<span>87%</span><i class="bat"></i></span></div>'
def st_phone(bar='', off=False):
    net = ic('cloudoff', 16) if off else ic('wifi', 16)
    return f'<div class="stb" style="{bar}"><span>9:41</span><span class="r">{net}{ic("sig",15)}<i class="bat"></i></span></div>'

def dev(kind, inner, zoom, dark=False, bar=''):
    cls = {'land': 'dev ipad land', 'port': 'dev ipad port', 'phone': 'dev phone'}[kind]
    return f'<div class="{cls}" style="zoom:{zoom}"><div class="scr{" dark" if dark else ""}" style="{bar}">{inner}</div></div>'

def cell(device_html, cap):
    return f'<div class="cell">{device_html}<div class="cap">{cap}</div></div>'

def sidebar(w=250, active='Climate', compact=False):
    items = [('today','Today','24'),('pulse','Pulse','3'),('brief','Briefings','1'),('star','Starred','18'),('hl','Highlights','')]
    h = f'<div class="sb col" style="width:{w}px"><div class="sb-h"><span class="wm">Paper</span><span class="sp"></span><span class="ib">{ic("sync",18)}</span><span class="ib">{ic("sidebar",19)}</span></div>'
    for icn, n, c in items:
        h += f'<div class="sb-i{" on" if n==active else ""}">{ic(icn,18)}{n}<span class="n">{c}</span></div>'
    h += '<div class="sb-g">Labels</div>'
    for n, c in LABELS.items():
        h += f'<div class="sb-i"><i class="lab" style="--c:{c}"></i>{n}<span class="n">{ {"Research":6,"Read later":11,"Climate desk":4}[n] }</span></div>'
    h += '<div class="sb-g">Folders</div>'
    h += f'<div class="sb-i{" on" if active=="Climate" else ""}">{ic("folder",18)}Climate<span class="n">9</span></div>'
    for code in ['HW','GR','FN']:
        h += f'<div class="sb-i sub">{fm(code)}{FEEDS[code][0]}<span class="n">{ {"HW":4,"GR":3,"FN":2}[code] }</span></div>'
    h += f'<div class="sb-i">{ic("folder",18)}City<span class="n">7</span></div>'
    h += f'<div class="sb-i">{ic("folder",18)}Tech<span class="n">5</span></div>'
    h += f'<div class="sb-i">{ic("phones",18)}Podcasts<span class="n">3</span></div>'
    h += '</div>'
    return h

ART_P = [
 'The tide gauge at the end of Pier 3 has recorded every high water since March 1986. It is not glamorous equipment. A float, a stilling well and a logger that a volunteer used to empty onto floppy disks.',
 'Read together, <mark class="hl">the forty years of readings show the mean high tide rising about 3.1 millimetres a year, slower than the figure quoted in the council report</mark> but faster than the one opponents of the wall keep repeating.',
 'PIP What has changed more is the spread. The highest ten tides of each decade have climbed twice as fast as the average. That is the number the engineers care about, because a wall is built for the worst morning, not the typical one.',
 'None of this settles the vote. It does move the argument from whether the water is rising to how much of the waterfront the city wants to protect, and who pays for the parts it does not.',
 'The gauge itself is due for replacement next spring. The volunteer who kept it running for most of the nineties still has the disks.',
]

def article(measure=620, h1=34, rs=18, rl=1.68, pad=0, labels=True, paras=5, sel=False, pips=True):
    ps = ART_P[:paras]
    if sel:
        ps = list(ps)
        ps[3] = 'None of this settles the vote. <span class="handle a"></span><span class="selt">It does move the argument from whether the water is rising to how much of the waterfront the city wants to protect</span><span class="handle b"></span>, and who pays for the parts it does not.'
    if not pips:
        ps = [p.replace('PIP ', '') for p in ps]
    lb = f'<div class="lbls">{chip("Research")}{chip("Climate desk")}{chip("",True)}</div>' if labels else '<div style="height:10px"></div>'
    return f'''<div class="art" style="max-width:{measure}px;padding:0 {pad}px;--h1:{h1}px;--rs:{rs}px;--rl:{rl}">
<div class="byl">{fm("HW","md")}<div><strong>Harbor Weekly</strong>Mara Ellison · 10 Dec · 12 min</div></div>
<h1>What a 40-year tide record says about the harbor wall</h1>{lb}
<div class="ct">{"".join(('<p class="pip">'+p[4:]+'</p>') if p.startswith('PIP ') else f"<p>{p}</p>" for p in ps)}</div></div>'''

def miniplayer(float_=False, wide=False):
    extra = f'<span>{ic("back",18)}<small style="font-size:9px;margin:0">15</small></span>' if False else ''
    ctl = '<span>15</span><span>' + ic('pause', 22) + '</span><span>30</span>'
    if wide: ctl = '<span style="color:var(--muted)">1.5×</span>' + ctl
    return f'''<div class="mp{" float" if float_ else ""}"><div class="prog"><i></i></div><div class="sq">LT</div>
<div style="min-width:0"><strong>Episode 88: The people who still fix radios</strong><small>Low Tide Radio · 16:12 of 42:30</small></div>
<div class="ctl">{ctl}</div></div>'''

def bottomnav(items, active, badges=None):
    badges = badges or {}
    h = '<div class="bn">'
    for icn, n in items:
        b = f'<span class="badge">{badges[n]}</span>' if n in badges else ''
        h += f'<div class="{"on" if n==active else ""}"><span class="pill">{ic(icn,21)}</span>{n}{b}</div>'
    return h + '</div>'

NAV_ADAPT = [('today','Today'),('pulse','Pulse'),('brief','Briefings'),('lib','Library')]
NAV_FOLIO = [('lib','Library'),('pulse','Pulse'),('brief','Briefings'),('search','Search')]

def brief_card():
    return f'''<div class="bcard"><div class="k"><span>Morning briefing</span><span style="color:var(--signal)">New · 07:02</span></div>
<h3>Council stalls on the harbor wall; heat-pump grants open early</h3>
<p>Six stories from 14 sources since yesterday evening. The flood study is the reason the vote slipped again.</p>
<div class="foot">{"".join(fm(c) for c in ["TO","HW","GR"])}<span>6 stories · 4 min</span></div></div>'''

def pcard(title, scope, new, arts, pubs, codes):
    return f'''<div class="pcard"><h4>{title}</h4><p>{scope}</p><div class="m"><span class="stack">{"".join(fm(c) for c in codes)}</span><span style="margin-left:6px"><b>{new} new</b> · {arts} articles · {pubs} sources</span></div></div>'''

PULSE = [
 ('Harbor wall funding','Plans, costs and the delayed council vote on the sea wall',3,14,6,['TO','HW','CB']),
 ('Heat-pump subsidy rollout','Grant rules, installer backlog and early uptake',2,9,4,['GR','FN']),
 ('Market Street bus lanes','Journey times, shop owners and the six-month review',0,7,3,['CB','TO']),
]

def pulse_thread(first_new=2):
    items = [
     ('07:40','new','The Overlook','Council delays the river crossing vote again','A procedural motion pushed the decision to January.'),
     ('06:15','new','Harbor Weekly','What a 40-year tide record says about the harbor wall',''),
     ('Tue','','City Bench','Flood study authors ask for eight more weeks',''),
     ('Mon','old','The Overlook','Wall opponents present an alternative marsh plan',''),
     ('Fri','old','Harbor Weekly','Engineers revise cost estimate to 41 million',''),
    ]
    h = '<ol class="pthr">'
    for t, c, pub, tt, q in items:
        qq = f'<q>{q}</q>' if q else ''
        h += f'<li class="{c}"><time>{t}</time><span class="d"></span><span><span class="pub">{pub}</span><span class="tt">{tt}</span>{qq}</span></li>'
    return h + '</ol>'

def page(title, body):
    sym = ''
    return f'''<!doctype html><html><head><meta charset="utf-8"><title>{title}</title><style>{CSS}</style></head><body><div class="wrap">{body}</div></body></html>'''

def write(name, title, body):
    p = os.path.join(OUT, name)
    with open(p, 'w') as f:
        f.write(page(title, body))
    print(p)

# ---------------- Directions: phones ----------------
def phone_folio():
    rows = row_cd(S[0]) + row_cd(S[3])
    inner = st_phone('--bar:var(--panel)') + f'''<div class="ab"><div><h1 style="font-family:Literata,Georgia,serif;font-weight:650">Climate</h1></div><span class="sp"></span><span class="ib">{ic("filter")}</span></div>
<div style="padding:0 20px 10px;background:var(--panel);border-bottom:1px solid var(--line);font-size:12.5px;color:var(--faint)">9 unread · Thursday 10 December</div>
<div class="grow ovh col">{rows}</div>''' + bottomnav(NAV_FOLIO, 'Library', {'Briefings': 1}) + '<div class="gbar"><i></i></div>'
    return dev('phone', inner, .52)

def phone_newsroom():
    rows = ''.join(row_dn(s) for s in S[:2]) + swiped(S[2], 'dn') + ''.join(row_dn(s) for s in S[3:12])
    inner = st_phone('--bar:var(--panel)') + f'''<div class="ab" style="padding-left:8px"><span class="ib">{ic("menu",22)}</span><h1 style="font-size:20px">All unread</h1><span class="sub">142</span><span class="sp"></span><span class="ib">{ic("search")}</span></div>
<div class="chips"><span class="on">Feeds</span><span>Pulse</span><span>Briefings</span><span>Starred</span></div>
<div class="grow ovh col">{rows}</div>
<div class="btb"><span>{ic("check")}</span><span style="width:auto;padding:0 14px;font-size:13px;font-weight:650;color:var(--ink)">Mark above as read</span><span>{ic("filter")}</span></div><div class="gbar"><i></i></div>'''
    return dev('phone', inner, .52)

def phone_adaptive_today():
    strip = ''.join(pcard(*p) for p in PULSE[:2])
    inner = st_phone('--bar:var(--panel)') + f'''<div class="ab"><h1>Today</h1><span class="sub">Synced 09:38</span><span class="sp"></span><span class="ib">{ic("search")}</span></div>
<div class="grow ovh col" style="background:var(--bg)"><div class="sec"><span>Briefing</span></div>{brief_card()}
<div class="sec"><span>Developing in Pulse</span><a>All 3</a></div><div class="strip">{strip}</div>
<div class="sec"><span>From your feeds · 24</span><a>Inbox</a></div>{row_ed(S[3], thumb=False)}{row_ed(S[4], thumb=False)}</div>
{miniplayer(True)}''' + bottomnav(NAV_ADAPT, 'Today', {'Briefings': 1}) + '<div class="gbar"><i></i></div>'
    return dev('phone', inner, .52)

# ---------------- Directions: iPad landscape ----------------
def ipad_folio():
    lst = ''.join(row_ed(s) for s in S[:6])
    inner = st_ipad() + f'''<div class="body"><div class="col" style="width:340px;border-right:1px solid var(--line);background:var(--panel)">
<div class="tb"><span class="ib">{ic("sidebar",19)}</span><h2>Climate</h2><span class="sub">9</span><span class="sp"></span><span class="ib">{ic("filter")}</span></div>
<div class="grow ovh">{lst}</div></div>
<div class="col grow rd"><div class="tb" style="background:var(--ps);border-color:transparent"><span class="sp"></span><span class="ib">Aa</span><span class="ib">{ic("tag")}</span><span class="ib">{ic("star")}</span><span class="ib">{ic("share")}</span></div>
<div class="grow ovh" style="padding:26px 0">{article(600, 38, 19, 1.72, labels=False, pips=False)}</div></div></div>'''
    return dev('land', inner, .6)

def ipad_newsroom():
    lst = ''.join(row_dn(s, sel=(i==0)) for i, s in enumerate(S))
    inner = st_ipad() + f'''<div class="body">{sidebar(220)}<div class="col" style="width:313px;border-right:1px solid var(--line);background:var(--panel)">
<div class="tb"><h2>Climate</h2><span class="sub">9 unread</span><span class="sp"></span><span class="ib">{ic("check")}</span><span class="ib">{ic("filter")}</span></div>
<div class="grow ovh">{lst}</div></div>
<div class="col grow rd"><div class="tb" style="background:var(--ps)"><span class="ib">Aa</span><span class="sp"></span><span class="ib">{ic("hl")}</span><span class="ib">{ic("tag")}</span><span class="ib">{ic("spark")}</span><span class="ib">{ic("star")}</span><span class="ib">{ic("share")}</span></div>
<div class="grow ovh" style="padding:24px 34px">{article(540, 28, 16.5, 1.6, paras=5)}</div></div></div>'''
    return dev('land', inner, .6)

def ipad_adaptive():
    lst = ''.join(row_ed(s, sel=(i==0)) for i, s in enumerate(S[:6]))
    inner = st_ipad() + f'''<div class="body"><div class="col" style="width:356px;border-right:1px solid var(--line);background:var(--panel)">
<div class="tb"><span class="ib">{ic("sidebar",19)}</span><h2>Inbox</h2><span class="sub">24</span><span class="sp"></span><span class="ib">{ic("search")}</span><span class="ib">{ic("filter")}</span></div>
<div class="grow ovh">{lst}</div>{miniplayer()}</div>
<div class="col grow rd"><div class="tb" style="background:var(--ps);border-color:transparent"><span class="ib">{ic("focus",18)}</span><span class="sp"></span><span class="ib">Aa</span><span class="ib">{ic("hl")}</span><span class="ib">{ic("tag")}</span><span class="ib">{ic("spark")}</span><span class="ib">{ic("star")}</span><span class="ib">{ic("share")}</span></div>
<div class="grow ovh" style="padding:22px 0">{article(620, 36, 18, 1.68)}</div></div></div>'''
    return dev('land', inner, .6)

dir_phones = '<div class="row">' + cell(phone_folio(), '<b>A. Paperback folio</b><br>Big cards, Literata headlines, 4-tab bar') + cell(phone_newsroom(), '<b>B. Newsroom desk</b><br>56dp rows, drawer, bottom triage bar. Row swiped right to mark read') + cell(phone_adaptive_today(), '<b>C. Adaptive split</b><br>Today: briefing, Pulse, then feeds. Floating player') + '</div>'
write('dir-phones.html', 'Directions on Android', dir_phones)

dir_ipads = ('<div class="row">' + cell(ipad_folio(), '<b>A. Paperback folio</b> · landscape. 340pt list + reader at 600pt measure. Sources slide over the list. Bars stay quiet.') + '</div>'
 + '<div class="row">' + cell(ipad_newsroom(), '<b>B. Newsroom desk</b> · 220 / 313 / 600pt, same as the web grid. Fast to triage, but the reader drops to 16.5pt Literata.') + '</div>'
 + '<div class="row">' + cell(ipad_adaptive(), '<b>C. Adaptive split</b> · 356pt list + 777pt reader. The sidebar button swaps the list pane for the folder tree. Focus drops to one pane.') + '</div>')
write('dir-ipads.html', 'Directions on iPad mini', dir_ipads)

# ---------------- Recommended: library + stories ----------------
def ipad_library():
    lst = ''.join(row_ed(s, sel=(i==0)) for i, s in enumerate(S[:6]))
    inner = st_ipad() + f'''<div class="body">{sidebar(250)}<div class="col" style="width:356px;border-right:1px solid var(--line);background:var(--panel)">
<div class="tb"><h2>Climate</h2><span class="sub">9 unread</span><span class="sp"></span><span class="ib">{ic("search")}</span><span class="ib">{ic("filter")}</span></div>
<div class="grow ovh">{lst}</div></div>
<div class="col grow rd"><div class="tb" style="background:var(--ps);border-color:transparent"><span class="sp"></span><span class="ib">Aa</span><span class="ib">{ic("star")}</span></div>
<div class="grow ovh" style="padding:18px 36px">{article(460, 28, 16, 1.6, labels=False, pips=False)}</div></div></div>'''
    return dev('land', inner, .6)

def phone_library():
    def li(icn, n, c='', on=False, sub=False, code=None):
        lead = fm(code) if code else ic(icn, 21)
        return f'<div style="display:flex;align-items:center;gap:14px;height:48px;padding:0 20px 0 {40 if sub else 20}px;font-size:15px;{"font-weight:650;background:var(--sel)" if on else ""}">{lead}<span>{n}</span><span style="margin-left:auto;color:var(--faint);font-size:13px">{c}</span></div>'
    body = (f'<div style="margin:6px 16px 10px;display:flex;align-items:center;gap:10px;height:46px;padding:0 14px;border-radius:23px;background:var(--soft);color:var(--muted);font-size:14px">{ic("search",19)}Search Paper</div>'
      + li('star','Starred','18') + li('hl','Highlights','36') + li('inbox','All articles','24')
      + '<div class="sec"><span>Labels</span><a>Edit</a></div>'
      + f'<div style="display:flex;gap:6px;padding:0 20px 8px;flex-wrap:wrap">{chip("Research")}{chip("Read later")}{chip("Climate desk")}</div>'
      + '<div class="sec"><span>Folders</span><a>Saved views</a></div>'
      + li('folder','Climate','9') + li('', 'Harbor Weekly','4',sub=True,code='HW') + li('', 'Grid Report','3',sub=True,code='GR') + li('', 'Field Notes','2',sub=True,code='FN')
      + li('folder','City','7') + li('folder','Tech','5') + li('phones','Podcasts','3')
      + f'<div style="margin:14px 16px;padding:12px 14px;border-radius:12px;border:1px solid var(--line);font-size:12.5px;color:var(--muted);display:flex;gap:10px;align-items:center">{ic("dl",18)}<span><b style="color:var(--ink);font-weight:650">132 articles offline</b> · 2 episodes · 410 MB</span></div>')
    inner = st_phone('--bar:var(--panel)') + f'''<div class="ab"><h1>Library</h1><span class="sp"></span><span class="ib">{ic("plus")}</span><span class="ib">{ic("more")}</span></div>
<div class="grow ovh" style="background:var(--panel)">{body}</div>''' + bottomnav(NAV_ADAPT, 'Library', {'Briefings': 1}) + '<div class="gbar"><i></i></div>'
    return dev('phone', inner, .62)

def phone_stories():
    rows = row_ed(S[0], thumb=False) + row_ed(S[1], thumb=False) + swiped(S[3]) + row_ed(S[4], thumb=False) + row_ed(S[5], thumb=False)
    inner = st_phone('--bar:var(--panel)') + f'''<div class="ab" style="padding-left:6px"><span class="ib">{ic("back",22)}</span><h1 style="font-size:22px">Climate</h1><span class="sub">9 unread</span><span class="sp"></span><span class="ib">{ic("filter")}</span></div>
<div class="chips"><span class="on">Unread</span><span>All</span><span>Starred</span><span>Offline</span></div>
<div class="grow ovh col">{rows}</div>{miniplayer(True)}''' + bottomnav(NAV_ADAPT, 'Library', {'Briefings': 1}) + '<div class="gbar"><i></i></div>'
    return dev('phone', inner, .62)

lib = ('<div class="row">' + cell(ipad_library(), '<b>iPad mini landscape, sources shown.</b> The sidebar button swaps a 250pt folder tree in. The list stays 356pt and the reader shrinks until you pick a feed, then the tree slides away.') + '</div>'
 + '<div class="row">' + cell(phone_library(), '<b>Android Library tab.</b> Search, labels, folders and the offline budget in one list') + cell(phone_stories(), '<b>Android story list.</b> Short right swipe toggles read. Long swipe stars. Left swipe opens labels (v1.1)') + '</div>')
write('rec-library.html', 'Library and stories', lib)

# ---------------- Recommended: reader ----------------
def ipad_reader_focus():
    notes = f'''<div class="mnote" style="top:300px;right:22px"><q>the forty years of readings show the mean high tide rising about 3.1 mm a year</q>Compare with the 4.4 mm figure on p.12 of the council report.<small>Note · 09:21</small></div>
<div class="mnote" style="top:470px;right:22px"><q>a wall is built for the worst morning</q>Ask the engineers which decade they designed for.<small>Note · 09:24 · Pencil</small></div>'''
    pencil = f'<div class="pencil" style="right:26px;bottom:72px"><span class="on">{ic("hl",20)}</span><span>{ic("note",20)}</span><span>{ic("eraser",20)}</span><span>{ic("pointer",20)}</span></div>'
    inner = st_ipad('9:41', '--bar:var(--ps)') + f'''<div class="body rd"><div class="col grow"><div class="tb" style="background:var(--ps);border-color:transparent"><span class="ib">{ic("back",20)}</span><span style="font-size:13px;color:var(--muted)">Inbox</span><span class="sp"></span><span class="ib">Aa</span><span class="ib on">{ic("hl")}</span><span class="ib">{ic("tag")}</span><span class="ib">{ic("spark")}</span><span class="ib">{ic("star")}</span><span class="ib">{ic("share")}</span></div>
<div class="grow ovh" style="position:relative;padding:20px 244px 0 0">{article(640, 38, 18, 1.68, pad=56, pips=False)}{notes}</div>{pencil}{miniplayer(wide=True)}</div></div>'''
    return dev('land', inner, .6)

def ipad_reader_port():
    inner = st_ipad('9:41', '--bar:var(--ps)') + f'''<div class="body rd"><div class="col grow"><div class="tb" style="background:var(--ps);border-color:transparent"><span class="ib">{ic("back",20)}</span><span style="font-size:13px;color:var(--muted)">Inbox</span><span class="sp"></span><span class="ib">Aa</span><span class="ib">{ic("hl")}</span><span class="ib">{ic("tag")}</span><span class="ib">{ic("spark")}</span><span class="ib">{ic("share")}</span></div>
<div class="grow ovh" style="padding:26px 0">{article(620, 40, 18, 1.68, pad=10)}</div>{miniplayer(wide=True)}</div></div>'''
    return dev('port', inner, .5)

def phone_reader():
    pop = f'<div class="pop" style="left:22px;top:610px"><span class="on">{ic("hl",16)}Highlight</span><span>{ic("note",16)}Note</span><span>{ic("spark",16)}Ask</span><span>{ic("copy",16)}</span></div>'
    inner = st_phone('--bar:var(--ps)') + f'''<div class="grow ovh rd" style="position:relative;padding:14px 0 0">{article(412, 27, 17.5, 1.64, pad=22, paras=4, sel=True)}{pop}</div>
{miniplayer()}<div class="btb" style="background:var(--ps)"><span>{ic("back",22)}</span><span>{ic("star",21)}</span><span>{ic("hl",21)}</span><span>{ic("spark",21)}</span><span>Aa</span><span>{ic("more",21)}</span></div><div class="gbar" style="--bar:var(--ps)"><i></i></div>'''
    return dev('phone', inner, .64, dark=True)

rdr = ('<div class="row">' + cell(ipad_reader_focus(), '<b>iPad mini landscape, Focus.</b> One pane, 640pt text column, 224pt margin rail for notes aligned to their passages. Pencil palette floats near the hand. Pencil drag highlights, finger scrolls.') + '</div>'
 + '<div class="row">' + cell(ipad_reader_port(), '<b>iPad mini portrait.</b> Single pane, 18pt Literata. Notes collapse to a gutter pip that opens a popover') + cell(phone_reader(), '<b>Android reader, dark.</b> Chrome sits in the bottom thumb zone. Long-press selection opens Highlight, Note, Ask') + '</div>')
write('rec-reader.html', 'Reader', rdr)

# ---------------- Recommended: briefings ----------------
def brief_doc(bh=32, bi=17, bs=21, bp=15.5):
    return f'''<header><span class="ed">Morning briefing · Thursday 10 December</span><h1>Council stalls on the harbor wall; heat-pump grants open early</h1><time>6 stories from 14 sources · ready 07:02</time></header>
<p class="intro">The vote on the sea wall slipped to January because the flood study is late. Grants for heat pumps open Monday, four days ahead of schedule.</p>
<div class="bst"><h2>The wall vote moves to January</h2><p>A procedural motion delayed the decision for the third time this year. The tide record published this morning makes the cost argument harder for both sides.</p>
<div class="srcs"><span>{fm("TO")}The Overlook</span><span>{fm("HW")}Harbor Weekly</span><span>{fm("CB")}City Bench</span></div></div>
<div class="bst"><h2>Heat-pump grants open Monday</h2><p>Installers say the household cap covers about two thirds of a typical quote. Expect a backlog into February.</p>
<div class="srcs"><span>{fm("GR")}Grid Report</span><span>{fm("FN")}Field Notes</span></div></div>'''

def ipad_briefings():
    lst = (f'<div class="gen"><b>Evening edition</b> is generating · 0:42<div class="bar"><i></i></div></div>'
      + '<div class="bl">'
      + '<button class="on unr"><span class="kd">Morning</span><time>07:02</time><strong>Council stalls on the harbor wall; heat-pump grants open early</strong></button>'
      + '<button><span class="kd">Evening</span><time>Wed</time><strong>Substation finishes early; ferry timetable letters</strong></button>'
      + '<button><span class="kd">Morning</span><time>Wed</time><strong>Flood study authors ask for more time</strong></button>'
      + '<button><span class="kd">Evening</span><time>Tue</time><strong>Bus lanes at six months; a library of tools</strong></button>'
      + '<button><span class="kd">Morning</span><time>Tue</time><strong>King tides return next week</strong></button></div>')
    inner = st_ipad() + f'''<div class="body"><div class="col" style="width:320px;border-right:1px solid var(--line);background:var(--panel)">
<div class="tb"><span class="ib">{ic("sidebar",19)}</span><h2>Briefings</h2><span class="sp"></span><span class="btn ghost" style="padding:6px 10px">{ic("plus",15)}New</span></div><div class="grow ovh">{lst}</div></div>
<div class="col grow" style="background:var(--soft)"><div class="grow ovh" style="padding:26px 0"><div class="bdoc" style="max-width:660px;margin:0 auto;padding:30px 40px;border:1px solid var(--line);border-radius:18px">{brief_doc()}
<div class="fb" style="border-top:1px solid var(--line);padding-top:16px"><span style="border:0;background:none;padding:0 4px 0 0">Was this useful?</span><span class="on">Useful</span><span>Too broad</span><span>Missed something</span></div></div></div></div></div>'''
    return dev('land', inner, .6)

def phone_briefing():
    inner = st_phone('--bar:var(--ps)') + f'''<div class="ab" style="padding-left:6px;background:var(--ps)"><span class="ib">{ic("back",22)}</span><span style="font-size:14px;color:var(--muted)">Briefings</span><span class="sp"></span><span class="ib">{ic("share")}</span></div>
<div class="grow ovh bdoc" style="padding:4px 22px 0;--bh:27px;--bi:16px;--bs:19px;--bp:15px">{brief_doc()}</div>
<div class="fb" style="flex:none;justify-content:center;padding:10px 12px;background:var(--panel);border-top:1px solid var(--line)"><span class="on">Useful</span><span>Too broad</span><span>Missed</span></div>''' + bottomnav(NAV_ADAPT, 'Briefings') + '<div class="gbar"><i></i></div>'
    return dev('phone', inner, .62)

def phone_brief_list():
    lst = ('<div class="bl">'
      + '<button class="unr"><span class="kd">Morning</span><time>07:02</time><strong>Council stalls on the harbor wall; heat-pump grants open early</strong></button>'
      + '<button><span class="kd">Evening</span><time>Wed</time><strong>Substation finishes early; ferry timetable letters</strong></button>'
      + '<button><span class="kd">Morning</span><time>Wed</time><strong>Flood study authors ask for more time</strong></button>'
      + '<button><span class="kd">Evening</span><time>Tue</time><strong>Bus lanes at six months; a library of tools</strong></button></div>')
    sheet = f'''<div class="scrim"></div><div class="sheet" style="padding:0 20px 24px"><div class="grab"></div>
<h3 style="margin:10px 0 4px;font-size:19px;letter-spacing:-.02em">New briefing</h3><p style="margin:0 0 16px;color:var(--muted);font-size:13.5px;line-height:1.5">Paper writes it on your server from what arrived since the last edition. You can leave this screen.</p>
<div style="display:flex;gap:8px;margin-bottom:16px"><span class="btn ghost" style="flex:1;justify-content:center">Morning</span><span class="btn" style="flex:1;justify-content:center">Evening</span></div>
<div class="gen" style="margin:0 0 14px"><b>Generating</b> · 0:42 · 9 of 16 sources read<div class="bar"><i></i></div></div>
<div style="font-size:12px;color:var(--faint);display:flex;gap:8px;align-items:center">{ic("brief",16)}A notification arrives when it's ready</div></div>'''
    inner = st_phone('--bar:var(--panel)') + f'''<div class="ab"><h1>Briefings</h1><span class="sp"></span><span class="ib">{ic("plus")}</span></div>
<div class="grow ovh" style="background:var(--panel)">{lst}</div>''' + bottomnav(NAV_ADAPT, 'Briefings') + '<div class="gbar"><i></i></div>' + sheet
    return dev('phone', inner, .62)

br = ('<div class="row">' + cell(ipad_briefings(), '<b>iPad mini landscape.</b> Editions on the left, the briefing as a 660pt front page. Generation runs on the server and shows progress in the list.') + '</div>'
 + '<div class="row">' + cell(phone_briefing(), '<b>Android briefing.</b> One column; feedback pinned above the tab bar') + cell(phone_brief_list(), '<b>Generate on demand.</b> Bottom sheet over the list. 409 resumes the running job') + '</div>')
write('rec-briefings.html', 'Briefings', br)

# ---------------- Recommended: Pulse + offline ----------------
def ipad_pulse():
    cl = ''
    for i, p in enumerate(PULSE):
        on = 'background:var(--sel);box-shadow:inset 3px 0 0 var(--ink);' if i == 0 else ''
        cl += f'<div style="padding:14px 18px;border-bottom:1px solid var(--line);{on}"><div style="font-size:15px;font-weight:720;letter-spacing:-.015em">{p[0]}</div><div style="font-size:12.5px;color:var(--muted);margin:3px 0 8px;line-height:1.4">{p[1]}</div><div class="pcard" style="all:unset"><div class="m" style="display:flex;gap:6px;align-items:center;font-size:11px;color:var(--faint)"><span class="stack">{"".join(fm(c) for c in p[5])}</span><span style="margin-left:6px">{"<b style=\"color:var(--signal)\">"+str(p[2])+" new</b> · " if p[2] else ""}{p[3]} articles · {p[4]} sources</span></div></div></div>'
    detail = f'''<div class="ph"><h2>Harbor wall funding</h2><p class="scope">Plans, costs and the delayed council vote on the sea wall. 14 articles from 6 sources since 2 Nov.</p></div>
<div style="display:flex;gap:6px;margin-top:14px"><span class="btn ghost">{ic("check",15)}Mark seen</span><span class="btn ghost">{ic("dl",15)}Save offline</span></div>
{pulse_thread()}
<div class="pq"><h5>{ic("spark",16)}Questions this story raises</h5><div>Which decade's storm data did the wall design use?</div><div>Who pays for the stretch south of Pier 5?</div></div>'''
    inner = st_ipad() + f'''<div class="body"><div class="col" style="width:356px;border-right:1px solid var(--line);background:var(--panel)">
<div class="tb"><span class="ib">{ic("sidebar",19)}</span><h2>Pulse</h2><span class="sub">3 developing</span></div><div class="grow ovh">{cl}</div></div>
<div class="col grow" style="background:var(--bg)"><div class="grow ovh" style="padding:28px 0"><div style="max-width:620px;margin:0 auto">{detail}</div></div></div></div>'''
    return dev('land', inner, .6)

def phone_pulse():
    inner = st_phone('--bar:var(--bg)') + f'''<div class="ab" style="padding-left:6px;background:var(--bg)"><span class="ib">{ic("back",22)}</span><span style="font-size:14px;color:var(--muted)">Pulse</span><span class="sp"></span><span class="ib">{ic("dl")}</span><span class="ib">{ic("more")}</span></div>
<div class="grow ovh" style="padding:0 20px"><div class="ph"><h2 style="font-size:24px">Harbor wall funding</h2><p class="scope" style="font-size:13.5px">Plans, costs and the delayed council vote on the sea wall.</p></div>
<div style="display:flex;gap:6px;margin-top:12px;overflow:hidden"><span class="chip">{fm("TO")}The Overlook</span><span class="chip">{fm("HW")}Harbor Weekly</span><span class="chip">{fm("CB")}City Bench</span></div>
<div style="--tt:44px">{pulse_thread()}</div></div>
<div style="flex:none;display:flex;gap:8px;padding:10px 16px;background:var(--panel);border-top:1px solid var(--line)"><span class="btn" style="flex:1;justify-content:center">{ic("check",16)}Mark 3 new as seen</span></div>''' + bottomnav(NAV_ADAPT, 'Pulse') + '<div class="gbar"><i></i></div>'
    return dev('phone', inner, .62)

def phone_offline():
    rows = row_ed(S[0], thumb=False) + row_ed(S[1], thumb=False)
    dimrow = f'<div class="dim">{row_ed(S[4], thumb=False)}</div>'
    inner = st_phone('--bar:var(--panel)', off=True) + f'''<div class="ab"><h1>Inbox</h1><span class="sub">24</span><span class="sp"></span><span class="ib">{ic("search")}</span></div>
<div class="off">{ic("cloudoff",16)}<span><b>Offline</b> · synced 07:40</span><span class="q">{ic("sync",12)}4 waiting</span></div>
<div class="grow ovh col">{rows}{row_ed(S[3], thumb=False)}{dimrow}<div style="padding:8px 20px;font-size:11.5px;color:var(--faint);display:flex;gap:6px;align-items:center">{ic("cloudoff",14)}Dimmed articles weren't saved. They open when you're back online.</div></div>
{miniplayer(True)}''' + bottomnav(NAV_ADAPT, 'Today') + '<div class="gbar"><i></i></div>'
    return dev('phone', inner, .62)

pl = ('<div class="row">' + cell(ipad_pulse(), '<b>iPad mini landscape Pulse.</b> Collections left, the web timeline thread right, with AI questions under it. New sources keep the signal red.') + '</div>'
 + '<div class="row">' + cell(phone_pulse(), '<b>Android Pulse collection.</b> Thread with 44dp time column, source chips, one thumb-zone action') + cell(phone_offline(), '<b>Offline commute.</b> No modal. A strip shows sync time and queued changes; unsaved articles dim') + '</div>')
write('rec-pulse.html', 'Pulse and offline', pl)
