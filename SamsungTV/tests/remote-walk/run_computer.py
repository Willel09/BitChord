import time, sys
from walk import *
s = Session("computer")
def nav(v):
    for i in range(3):
        st = s.state()
        if st["layer"] == "shell": break
        s.key("back", 0.5)
    s.focus("nav-" + v); s.key("ok", 1.2)
try:
    views = sys.argv[1:] or ["home","search","playlists","albums","artists","songs","queue","settings"]
    for v in views:
        t=time.time()
        nav(v)
        print("after ok:", v, s.state()["wid"], s.state()["layer"])
        s.audit("c-" + v)
        print("secs", round(time.time()-t))
finally:
    s.close()
