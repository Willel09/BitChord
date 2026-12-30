from walk import *
s=Session("youtube")
def run(seq,w=0.4):
    out=[k+">"+str(s.key(k,w)["wid"])[:26] + ("!OFF" if s.state()["offscreen"] else "") for k in seq.split()]
    print(seq,"\n  ",out)
try:
    for kind,i in (("album",3),("artist",4),("playlist",5)):
        s.focus("nav-search"); s.key("ok",3); s.focus("search-input"); s.key("ok",.5)
        s.js("var i=document.getElementById('search-input'); i.value='daft punk'; i.dispatchEvent(new Event('input')); return 1",4); s.key("ok",3)
        s.focus("filters-%d"%i); s.key("ok",5)
        run("down down down"); 
        s.focus(s.js("return __w.wid(document.querySelector('#main .card.focusable, #main [data-action=lib-open]'))")); s.key("ok",6)
        st=s.state(); print(kind,"page:",st["wid"],st["h1"],st["toast"])
        s.shot("y-"+kind+"-open"); print("scrollTop", s.js("return document.getElementById('main').scrollTop")); run("up"); s.shot("y-"+kind+"-up"); run("back",2)
    print(s.js("return window.__errors"))
finally: s.close()
