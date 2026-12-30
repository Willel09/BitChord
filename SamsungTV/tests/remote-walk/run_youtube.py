import time
from walk import *
exec(open('flows.py').read().split('s = Session')[0])
s = Session("youtube")
def p(label, st=None):
    st = st or s.state(); a = st.get("audio") or {}
    print(f"{label:22} {st['layer']:7} {str(st['wid'])[:34]:34} {str(st['text'])[:24]!r:26} h1={str(st['h1'])[:22]!r} a={a.get('paused')},{a.get('t')}/{a.get('dur')} {st['toast'] or ''} {'OFFSCREEN' if st['offscreen'] else ''} {st['covered'] or ''}")
    return st
def K(seq,label=None,wait=0.3):
    s.key(seq,wait); return p(label or seq)
def walk(label,n,d="down"):
    seq=[]
    for i in range(n):
        st=s.key(d,0.25); seq.append(st["wid"][:18]+("!OFF" if st["offscreen"] else "")+("!COV "+str(st["covered"]) if st["covered"] else ""))
        if st["wid"].startswith("bar"): break
    print(label,seq)
def nav(v):
    for i in range(3):
        if s.state()["layer"]!="shell": s.key("back",0.6)
    s.focus("nav-"+v); return K("ok","open "+v,4)
try:
    s.audit("y-home")
    s.focus("home-signin") ; walk("home down",14); s.shot("y-home-deep")
    nav("home"); walk("home right on a shelf",3,"down"); walk("right",12,"right"); s.shot("y-home-right")
    s.focus(s.js("return __w.wid(document.querySelector('#main .card'))")); K("ok","open card",6); s.shot("y-card"); s.audit("y-card"); walk("card down",8)
    K("back","back",2)
    nav("playlists"); s.audit("y-library"); s.shot("y-library")
    nav("search"); s.focus("search-input"); K("ok","type",0.5)
    s.js("var i=document.getElementById('search-input'); i.value='daft punk'; i.dispatchEvent(new Event('input')); return 1",5); K("ok","done",4)
    walk("search down",6); s.shot("y-search")
    nav("search"); time.sleep(1)
    s.focus(s.js("return __w.wid(document.querySelector('#main .row-main'))")); K("ok","play",8); K("right","more"); K("ok","sheet",1); s.shot("y-sheet"); s.audit("y-sheet"); K("back","close",1)
    s.focus("bar-track"); K("ok","player",4); s.shot("y-player"); s.audit("y-player")
    s.focus("np-lyrics-btn"); K("ok","lyrics",8); s.shot("y-lyrics")
    s.focus("np-tab-queue"); K("ok","upnext",1); s.focus("np-toggle"); K("right right right","to list"); walk("upnext",14); s.shot("y-upnext")
    time.sleep(20); p("later"); 
    K("back","back",1); K("back","back",2); K("back","back",2); K("back","back",2); K("back","back",2); s.shot("y-back")
    nav("settings"); s.audit("y-settings"); s.shot("y-settings")
    s.focus("set-signin"); K("ok","sign in",6); s.shot("y-signin"); s.audit("y-signin"); K("back","back from signin",2); s.shot("y-after-signin")
    print(s.js("return window.__errors"))
    print([l for l in s.relay.LOG if l[1]>=300])
finally:
    s.close()
s = Session("setup")
try:
    p("setup"); s.audit("setup"); K("back","back on setup",1); K("back","back again",1)
    s.focus("setup-host"); K("ok","type host"); K("down","down leaves input"); 
    print(s.js("return window.__errors"))
finally:
    s.close()
