import time, sys
from walk import *
s = Session("computer")
def p(label, st=None):
    st = st or s.state()
    a = st.get("audio") or {}
    print(f"{label:22} {st['layer']:7} {str(st['wid'])[:34]:34} {str(st['text'])[:24]!r:26} h1={str(st['h1'])[:22]!r} a={a.get('paused')},{a.get('t')}/{a.get('dur')} {'OFFSCREEN' if st['offscreen'] else ''} {st['covered'] or ''}")
    return st
def K(seq, label=None, wait=0.3):
    s.key(seq, wait); return p(label or seq)
def walk_down(label, n=30, d="down"):
    seq=[]
    for i in range(n):
        st=s.key(d,0.25)
        seq.append(st["wid"][:22] + ("!OFF" if st["offscreen"] else "") + ("!COV" if st["covered"] else ""))
        if len(seq)>1 and seq[-1]==seq[-2]: break
        if st["wid"].startswith("bar"): break
    print(label, d, seq)
try:
    p("start")
    K("left"); K("down down down", "to Albums"); K("ok","open albums",1.0)
    walk_down("albums grid")
    K("back","back from bar",0.6); K("back","back",0.6); K("back","back",0.6); K("back","back",0.6); s.shot("f-exit-dialog")
    K("back","back closes dialog",0.6)
    s.focus("nav-playlists"); K("ok","playlists",1); K("ok","open playlist",1.2); walk_down("playlist"); s.shot("f-playlist-bottom")
    walk_down("playlist up","30" and 30,"up"); K("down","down (memory?)"); K("down","down again"); 
    s.focus("pl-play"); K("ok","play",2.5); s.shot("f-playing")
    K("down","down row1"); K("down","down row2"); K("ok","play row",2); K("right","more"); K("ok","sheet",0.6); s.shot("f-sheet"); walk_down("sheet",8); K("back","back closes sheet",0.6)
    s.focus("bar-track"); K("ok","open player",1.5); s.shot("f-player")
    K("up","seek bar"); K("right","+10",0.7); K("right","+10",0.7); K("left","-10",0.7); K("ok","ok on seek (pause?)",0.7); K("ok","ok again",1); K("down","down"); 
    K("right right right right right","far right"); K("left left left left left left","far left")
    s.focus("np-lyrics-btn"); K("ok","lyrics",2); s.shot("f-lyrics"); K("down","into lyrics"); walk_down("lyrics scroll",6); K("left","left out"); K("right","right"); 
    time.sleep(6); s.shot("f-lyrics-later"); p("later")
    s.focus("np-tab-queue"); K("ok","up next tab",0.8); K("down","into list"); walk_down("upnext",8); K("ok","play upnext",2); s.shot("f-upnext-played")
    K("back","back1",1); K("back","back2",1); K("back","back3",1); K("back","back4",1); K("back","back5",1); K("back","back6",1); s.shot("f-back-end")
    print(s.js("return window.__errors"))
finally:
    s.close()
